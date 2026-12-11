"""
GET  /chats                                list user's chat threads
GET  /chats/{thread_id}                    chat header info
GET  /chats/{thread_id}/messages?after=0   load messages newer than "after"
POST /chats/{thread_id}/messages           send a message   {"text": "..."}
POST /chats/{thread_id}/read               mark incoming messages in chat as read
GET  /users/{user_id}/online-status        check if user was active in last 60s

create_chat_for_request() makes a chat when a rental request is accepted.
"""
from datetime import datetime, timezone
import os
import time
from typing import Optional

import cloudinary
import cloudinary.uploader
from fastapi import APIRouter, Depends, File, HTTPException, UploadFile, status
from fastapi.security import HTTPBearer
from pydantic import BaseModel
from sqlalchemy import func
from sqlalchemy.orm import Session

from database import get_db
from models import ChatThread, Listing, Message, RentalRequest, ThreadParticipant, User
from session import get_current_user, get_user_last_seen
from cloudinary_utils import SMALL_PHOTO

# HTTPBearer adds the "Authorize" button in /docs. The real login check is
# still done by get_current_user.
router = APIRouter(tags=["chats"], dependencies=[Depends(HTTPBearer(auto_error=False))])

MAX_MESSAGE_LENGTH = 1000
ONLINE_WINDOW_SECONDS = 60

MSG_CHAT_NOT_FOUND = "Chat not found"
MSG_NOT_IN_CHAT = "You are not part of this chat"
MSG_EMPTY = "Please type a message"
MSG_TOO_LONG = f"Message can be at most {MAX_MESSAGE_LENGTH} characters"
MSG_CLOSED = "This chat is closed"

typing_status = {}


class NewMessage(BaseModel):
    text: str


def _format_utc_iso(dt: Optional[datetime]) -> Optional[str]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def _is_online(lastseen: Optional[datetime]) -> bool:
    if lastseen is None:
        return False
    if lastseen.tzinfo is None:
        lastseen = lastseen.replace(tzinfo=timezone.utc)
    elapsed = (datetime.now(timezone.utc) - lastseen.astimezone(timezone.utc)).total_seconds()
    return elapsed <= ONLINE_WINDOW_SECONDS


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


@router.get("/users/{user_id}/online-status")
def get_user_online_status(
    user_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    target = db.get(User, user_id)
    if target is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found")
    last_seen = get_user_last_seen(target.userid)
    return {
        "user_id": target.userid,
        "is_online": _is_online(last_seen),
        "last_seen": _format_utc_iso(last_seen),
    }


@router.get("/chats")
def list_my_chats(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Inbox threads for the logged-in user (excludes completed listings)."""
    my_thread_ids = [
        row[0]
        for row in db.query(ThreadParticipant.threadid)
        .filter(ThreadParticipant.userid == user.userid)
        .all()
    ]
    if not my_thread_ids:
        return {"data": {"items": []}}

    threads = (
        db.query(ChatThread)
        .filter(ChatThread.threadid.in_(my_thread_ids))
        .order_by(ChatThread.createdat.desc(), ChatThread.threadid.desc())
        .all()
    )

    # SPEED: this used to run 4 queries for EVERY chat (listing, other person,
    # last message, unread count). Now it's 4 queries in total, whatever the
    # number of chats, and we match the results up in Python.
    listing_ids = {t.listingid for t in threads if t.listingid}
    listings_by_id = {
        l.listingid: l
        for l in db.query(Listing).filter(Listing.listingid.in_(listing_ids)).all()
    } if listing_ids else {}

    other_by_thread = {}
    for thread_id, other_user in (
        db.query(ThreadParticipant.threadid, User)
        .join(User, ThreadParticipant.userid == User.userid)
        .filter(
            ThreadParticipant.threadid.in_(my_thread_ids),
            User.userid != user.userid,
        )
        .all()
    ):
        other_by_thread.setdefault(thread_id, other_user)

    # Newest message per chat: messages sorted newest first, keep the first one seen.
    last_by_thread = {}
    unread_by_thread = {}
    newest_ids = (
        db.query(Message.threadid, func.max(Message.messageid))
        .filter(Message.threadid.in_(my_thread_ids))
        .group_by(Message.threadid)
        .all()
    )
    newest_message_ids = [mid for _, mid in newest_ids]
    if newest_message_ids:
        for m in db.query(Message).filter(Message.messageid.in_(newest_message_ids)).all():
            last_by_thread[m.threadid] = m
    for thread_id, count in (
        db.query(Message.threadid, func.count(Message.messageid))
        .filter(
            Message.threadid.in_(my_thread_ids),
            Message.senderid != user.userid,
            Message.isread.isnot(True),
        )
        .group_by(Message.threadid)
        .all()
    ):
        unread_by_thread[thread_id] = count

    items = []
    for thread in threads:
        listing = listings_by_id.get(thread.listingid) if thread.listingid else None
        if listing is not None and (listing.status or "").lower() == "complete":
            continue

        other = other_by_thread.get(thread.threadid)
        last_msg = last_by_thread.get(thread.threadid)
        unread_count = unread_by_thread.get(thread.threadid, 0)

        if last_msg is None:
            preview = "No messages yet"
            last_at = _format_utc_iso(thread.createdat)
        else:
            if last_msg.text and last_msg.text.strip():
                preview = last_msg.text.strip()
            elif last_msg.imageurl:
                preview = "Sent a photo"
            else:
                preview = "New message"
            last_at = _format_utc_iso(last_msg.sentat)

        items.append({
            "thread_id": thread.threadid,
            "other_user_id": other.userid if other else None,
            "other_user_name": other.name if other else "Unknown user",
            "listing_id": listing.listingid if listing else None,
            "listing_title": listing.title if listing else "Item removed",
            "last_message": preview,
            "last_message_at": last_at,
            "unread_count": unread_count,
        })

    items.sort(key=lambda x: x["last_message_at"] or "", reverse=True)
    return {"data": {"items": items}}


@router.post("/chats/{thread_id}/read")
def mark_chat_read(
    thread_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Marks all unread messages sent by others in this thread as read."""
    _get_my_thread(db, thread_id, user.userid)

    db.query(Message).filter(
        Message.threadid == thread_id,
        Message.senderid != user.userid,
        Message.isread.isnot(True),
    ).update({"isread": True}, synchronize_session=False)
    db.commit()
    return {"message": "OK"}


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

    typing_status.get(thread_id, {}).pop(user.userid, None)  # Clear typing status for this user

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
    existing = (db.query(ChatThread)
    .filter(ChatThread.listingid == listing.listingid,
            ChatThread.borrowerid == request.borrowerid,
            ChatThread.isclosed.isnot(True))
    .first()
    )
    if existing is not None:
        return existing.threadid

    thread = ChatThread(listingid=listing.listingid, borrowerid=request.borrowerid)
    db.add(thread)
    db.flush()  # gives us thread.threadid before the commit

    db.add_all([
        ThreadParticipant(threadid=thread.threadid, userid=listing.userid),
        ThreadParticipant(threadid=thread.threadid, userid=request.borrowerid),
    ])
    db.flush()   # participants must exist before the message
    db.add(Message(
    threadid=thread.threadid,
    senderid=request.borrowerid,
    text=f"I'm interested in {listing.title}",
    ))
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
        upload_result = cloudinary.uploader.upload(
            file.file, folder="campusconnect_chat", transformation=SMALL_PHOTO
        )
        image_url = upload_result.get("secure_url")
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"Image upload failed: {str(e)}")

    # 4. Save the message in the database
    message = Message(threadid=thread_id, senderid=user.userid, text=None, imageurl=image_url)
    db.add(message)
    db.commit()

    typing_status.get(thread_id, {}).pop(user.userid, None)  # Clear typing status for this user

    db.refresh(message)

    # 5. Return the saved message
    return {"data": _message_to_dict(message, user.userid)}


""" @router.post("/chats/{thread_id}/typing")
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
    status_info = typing_status.get(thread_id)
    if status_info and status_info["user_id"] != user.userid:
        # If the other person typed in the last 3 seconds, they are typing
        if time.time() - status_info["time"] < 10:
            return {"is_typing": True}
    return {"is_typing": False} """

TYPING_TTL_SECONDS = 5

def _utcnow_naive():
    return datetime.now(timezone.utc).replace(tzinfo=None)

@router.post("/chats/{thread_id}/typing")
def set_typing(thread_id: int, user: User = Depends(get_current_user),
               db: Session = Depends(get_db)):
    _get_my_thread(db, thread_id, user.userid)
    me = db.get(ThreadParticipant, (thread_id, user.userid))
    me.typingat = _utcnow_naive()
    db.commit()
    return {"message": "OK"}

@router.get("/chats/{thread_id}/typing")
def get_typing(thread_id: int, user: User = Depends(get_current_user),
               db: Session = Depends(get_db)):
    _get_my_thread(db, thread_id, user.userid)
    other = (db.query(ThreadParticipant)
             .filter(ThreadParticipant.threadid == thread_id,
                     ThreadParticipant.userid != user.userid)
             .first())
    is_typing = bool(
        other and other.typingat
        and (_utcnow_naive() - other.typingat).total_seconds() < TYPING_TTL_SECONDS
    )
    return {"is_typing": is_typing}