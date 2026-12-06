"""
GET  /chats/{thread_id}                    chat header info
GET  /chats/{thread_id}/messages?after=0   load messages newer than "after"
POST /chats/{thread_id}/messages           send a message   {"text": "..."}

create_chat_for_request() makes a chat when a rental request is accepted.

"""
from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.security import HTTPBearer
from pydantic import BaseModel
from sqlalchemy.orm import Session

from database import get_db
from models import ChatThread, Listing, Message, RentalRequest, ThreadParticipant, User
from session import get_current_user

import cloudinary
import cloudinary.uploader
from fastapi import UploadFile, File
import os
import time

# HTTPBearer adds the "Authorize" button in /docs. The real login check is
# still done by get_current_user.
router = APIRouter(tags=["chats"], dependencies=[Depends(HTTPBearer(auto_error=False))])

MAX_MESSAGE_LENGTH = 1000

MSG_CHAT_NOT_FOUND = "Chat not found"
MSG_NOT_IN_CHAT = "You are not part of this chat"
MSG_EMPTY = "Please type a message"
MSG_TOO_LONG = f"Message can be at most {MAX_MESSAGE_LENGTH} characters"
MSG_CLOSED = "This chat is closed"

typing_status = {}

class NewMessage(BaseModel):
    text: str


def _get_my_thread(db: Session, thread_id: int, user_id: int) -> ChatThread:
    """Returns the chat only if it exists AND this user is in it."""
    thread = db.get(ChatThread, thread_id)
    if thread is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=MSG_CHAT_NOT_FOUND)
    if db.get(ThreadParticipant, (thread_id, user_id)) is None:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=MSG_NOT_IN_CHAT)
    return thread


def _message_to_dict(message: Message, my_user_id: int) -> dict:
    return {
        "message_id": message.messageid,
        "sender_id": message.senderid,
        "is_mine": message.senderid == my_user_id,
        "text": message.text,
        "image_url": message.imageurl,
        # Supabase saves UTC time. The "Z" tells Flutter that it is UTC.
        "sent_at": message.sentat.isoformat() + "Z" if message.sentat else None,
    }


@router.get("/chats/{thread_id}")
def get_chat_header(
    thread_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    thread = _get_my_thread(db, thread_id, user.userid)

    other = (
        db.query(User)
        .join(ThreadParticipant, ThreadParticipant.userid == User.userid)
        .filter(ThreadParticipant.threadid == thread_id, User.userid != user.userid)
        .first()
    )
    listing = db.get(Listing, thread.listingid) if thread.listingid else None

    return {
        "thread_id": thread.threadid,
        "other_user_id": other.userid if other else None,
        "other_user_name": other.name if other else "Unknown user",
        "listing_id": listing.listingid if listing else None,
        "listing_title": listing.title if listing else "Item removed",
        "listing_image_url": listing.photourl if listing else "",
        "is_closed": bool(thread.isclosed),
    }


@router.get("/chats/{thread_id}/messages")
def get_messages(
    thread_id: int,
    after: int = 0,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _get_my_thread(db, thread_id, user.userid)

    rows = (
        db.query(Message)
        .filter(Message.threadid == thread_id, Message.messageid > after)
        .order_by(Message.messageid.asc())
        .all()
    )
    return {"data": {"items": [_message_to_dict(m, user.userid) for m in rows]}}


@router.post("/chats/{thread_id}/messages", status_code=status.HTTP_201_CREATED)
def send_message(
    thread_id: int,
    body: NewMessage,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    thread = _get_my_thread(db, thread_id, user.userid)
    if thread.isclosed:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_CLOSED)

    clean_text = body.text.strip()
    if not clean_text:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=MSG_EMPTY)
    if len(clean_text) > MAX_MESSAGE_LENGTH:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=MSG_TOO_LONG)

    message = Message(threadid=thread_id, senderid=user.userid, text=clean_text)
    db.add(message)
    db.commit()
    db.refresh(message)
    return {"data": _message_to_dict(message, user.userid)}


def create_chat_for_request(db: Session, request_id: int) -> int:
    """Makes the chat for an accepted request and returns its thread id.
    It does NOT commit: the caller commits, so approve + chat are saved together."""
    request = db.get(RentalRequest, request_id)
    listing = db.get(Listing, request.listingid)

    # If these two people already have a chat about this item, reuse it.
    borrower_threads = db.query(ThreadParticipant.threadid).filter(
        ThreadParticipant.userid == request.borrowerid
    )
    existing = (
        db.query(ChatThread)
        .filter(ChatThread.listingid == listing.listingid,
                ChatThread.threadid.in_(borrower_threads),
                ChatThread.isclosed.isnot(True))
        .first()
    )
    if existing is not None:
        return existing.threadid

    thread = ChatThread(listingid=listing.listingid)
    db.add(thread)
    db.flush()  # gives us thread.threadid before the commit

    db.add_all([
        ThreadParticipant(threadid=thread.threadid, userid=listing.userid),
        ThreadParticipant(threadid=thread.threadid, userid=request.borrowerid),
        Message(threadid=thread.threadid, senderid=request.borrowerid,
                text=f"I'm interested in {listing.title}"),
    ])
    db.flush()
    return thread.threadid

@router.post("/chats/{thread_id}/upload-image")
def upload_chat_image(
    thread_id: int,
    file: UploadFile = File(...),
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    # 1. Verify user is in the chat
    thread = _get_my_thread(db, thread_id, user.userid)
    if thread.isclosed:
        raise HTTPException(status_code=409, detail=MSG_CLOSED)
        
    # 2. Configure Cloudinary (it automatically reads CLOUDINARY_URL from .env)
    cloudinary.config(secure=True)
    
    try:
        # 3. Upload the file to Cloudinary
        upload_result = cloudinary.uploader.upload(file.file, folder="campusconnect_chat")
        image_url = upload_result.get("secure_url")
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"Image upload failed: {str(e)}")

    # 4. Save the message in the database
    message = Message(threadid=thread_id, senderid=user.userid, text=None, imageurl=image_url)
    db.add(message)
    db.commit()
    db.refresh(message)
    
    # 5. Return the saved message
    return {"data": _message_to_dict(message, user.userid)}

@router.post("/chats/{thread_id}/typing")
def set_typing(
    thread_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _get_my_thread(db, thread_id, user.userid)
    typing_status[thread_id] = {"user_id": user.userid, "time": time.time()}
    print(f"=== PING RECEIVED: User {user.userid} is typing in thread {thread_id} ===")
    return {"message": "OK"}

@router.get("/chats/{thread_id}/typing")
def get_typing(
    thread_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _get_my_thread(db, thread_id, user.userid)
    status = typing_status.get(thread_id)
    if status and status["user_id"] != user.userid:
        # If the other person typed in the last 3 seconds, they are typing
        if time.time() - status["time"] < 3:
            return {"is_typing": True}
    return {"is_typing": False}