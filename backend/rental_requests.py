"""
Rental requests.

SCRUM-37  POST /listings/{listing_id}/request        borrower sends a request ("I'm interested")
          GET  /listings/{listing_id}/request-status  for the detail page button
SCRUM-38  GET  /requests/incoming                     owner's pending requests (dashboard)
SCRUM-53  GET  /requests/outgoing                     borrower's own requests + their status
SCRUM-39  POST /requests/{request_id}/approve         owner approves one request,
                                                      the other pending ones are declined
SCRUM-49  (same endpoint) body {"end_time": ...}      owner sets when the rental ends;
                                                      a rental starts now and the listing
                                                      becomes Active (leaves the feed)

Uses the existing Supabase tables:
    rental_requests(requestid, listingid, borrowerid, status, requestedat)
    rentals(rentalid, requestid, listingid, borrowerid, lenderid, starttime, endtime, status)

Times are stored in UTC (timestamp without time zone).
"""
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel
from sqlalchemy import text
from sqlalchemy.orm import Session

from database import get_db
from models import Listing, User
from session import get_current_user
from chats import create_chat_for_request

router = APIRouter(tags=["rental requests"])

# Values of the Postgres enums (checked in Supabase: requeststatus = pending /
# approved / declined). They are put straight into the SQL, never user input.
# An empty listing status counts as available, same as listings.py.
REQUEST_PENDING = "pending"
REQUEST_APPROVED = "approved"
REQUEST_DECLINED = "declined"
LISTING_AVAILABLE = "available"
LISTING_ACTIVE = "active"    # SCRUM-49: rented out, hidden from the feed
RENTAL_ACTIVE = "active"     # rentalstatus = active / overdue / complete

MSG_LISTING_NOT_FOUND = "Listing not found"
MSG_OWN_LISTING = "You can't request your own listing"
MSG_NOT_AVAILABLE = "This item is no longer available"
MSG_ALREADY_REQUESTED = "You have already requested this item"
MSG_REQUEST_SENT = "Request sent! The owner will see it on their dashboard"
MSG_REQUEST_NOT_FOUND = "Request not found"
MSG_NOT_YOUR_LISTING = "Only the item's owner can approve requests"
MSG_NOT_PENDING = "This request is no longer pending"
MSG_ALREADY_APPROVED = "You already approved a request for this item"
MSG_APPROVED = "Request approved"
MSG_END_IN_PAST = "The end date and time must be in the future"
MSG_END_TOO_LATE = "The end date is longer than this item's maximum rental duration ({days} days)"


def _get_listing_or_404(db: Session, listing_id: int) -> Listing:
    listing = db.get(Listing, listing_id)
    if listing is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=MSG_LISTING_NOT_FOUND)
    return listing


def _my_pending_request_id(db: Session, listing_id: int, borrower_id: int):
    return db.execute(
        text(f"""
            SELECT requestid FROM rental_requests
            WHERE listingid = :listing AND borrowerid = :borrower
              AND status = '{REQUEST_PENDING}'
        """),
        {"listing": listing_id, "borrower": borrower_id},
    ).scalar()



# ---------- SCRUM-37: send a request ----------

@router.post("/listings/{listing_id}/request", status_code=status.HTTP_201_CREATED)
def request_listing(
    listing_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    listing = _get_listing_or_404(db, listing_id)

    if listing.userid == user.userid:  # FR-3.2: no renting your own item
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=MSG_OWN_LISTING)
    if (listing.status or LISTING_AVAILABLE) != LISTING_AVAILABLE:  # already rented out (Active)
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_NOT_AVAILABLE)
    if _my_pending_request_id(db, listing_id, user.userid) is not None:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_ALREADY_REQUESTED)

    request_id = db.execute(
        text(f"""
            INSERT INTO rental_requests (listingid, borrowerid, status, requestedat)
            VALUES (:listing, :borrower, '{REQUEST_PENDING}', CURRENT_TIMESTAMP)
            RETURNING requestid
        """),
        {"listing": listing_id, "borrower": user.userid},
    ).scalar()

     # Save an alert for the owner. It stays until they delete it.
    db.execute(
        text("""
            INSERT INTO notifications (userid, requestid, createdat)
            VALUES (:owner, :request, CURRENT_TIMESTAMP)
        """),
        {"owner": listing.userid, "request": request_id},
    )
    db.commit()

    # TODO (Sprint 4, chat): FR-3.1 also opens a chat thread with an "interested" message.
    return {"request_id": request_id, "status": REQUEST_PENDING, "message": MSG_REQUEST_SENT}


@router.get("/listings/{listing_id}/request-status")
def request_status(
    listing_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Tells the detail page which button to show:
    owner -> no button, already requested -> "Requested", otherwise -> "Request for Rent"."""
    listing = _get_listing_or_404(db, listing_id)
    return {
        "is_owner": listing.userid == user.userid,
        "already_requested": _my_pending_request_id(db, listing_id, user.userid) is not None,
        "listing_available": (listing.status or LISTING_AVAILABLE) == LISTING_AVAILABLE,
    }


# ---------- SCRUM-39 + SCRUM-49: owner approves one request ----------

class ApproveRequest(BaseModel):
    end_time: datetime  # when the rental ends, e.g. "2026-12-03T17:00:00Z"


def _utc_naive(value: datetime) -> datetime:
    """Store everything as UTC without a time zone (what the DB columns hold).
    A time with no zone is taken to be UTC already."""
    if value.tzinfo is not None:
        value = value.astimezone(timezone.utc).replace(tzinfo=None)
    return value


@router.post("/requests/{request_id}/approve")
def approve_request(
    request_id: int,
    body: ApproveRequest,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """FR-3.4: approve one request; every other pending request for the same
    item is declined automatically, so the owner doesn't have to do it by hand.
    SCRUM-49: the rental starts now and ends at body.end_time; the listing
    becomes Active so it leaves the public listings page."""
    row = db.execute(
        text("SELECT listingid, status FROM rental_requests WHERE requestid = :id"),
        {"id": request_id},
    ).fetchone()
    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=MSG_REQUEST_NOT_FOUND)
    listing_id, request_status_value = row[0], row[1]

    listing = _get_listing_or_404(db, listing_id)
    if listing.userid != user.userid:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=MSG_NOT_YOUR_LISTING)
    if request_status_value != REQUEST_PENDING:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_NOT_PENDING)
    if (listing.status or LISTING_AVAILABLE) != LISTING_AVAILABLE:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_NOT_AVAILABLE)

    already_approved = db.execute(
        text(f"""
            SELECT requestid FROM rental_requests
            WHERE listingid = :listing AND status = '{REQUEST_APPROVED}'
        """),
        {"listing": listing_id},
    ).scalar()
    if already_approved is not None:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_ALREADY_APPROVED)

    # SCRUM-49: the end must be in the future and within the listing's max duration (days).
    start_time = datetime.now(timezone.utc).replace(tzinfo=None, microsecond=0)
    end_time = _utc_naive(body.end_time).replace(microsecond=0)
    max_days = listing.maxduration or 1
    if end_time <= start_time:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=MSG_END_IN_PAST)
    if end_time > start_time + timedelta(days=max_days):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST, detail=MSG_END_TOO_LATE.format(days=max_days)
        )
    borrower_id = db.execute(
        text("SELECT borrowerid FROM rental_requests WHERE requestid = :id"), {"id": request_id}
    ).scalar()

    # All four changes are committed together: either all happen or none do.
    db.execute(
        text(f"UPDATE rental_requests SET status = '{REQUEST_APPROVED}' WHERE requestid = :id"),
        {"id": request_id},
    )
    declined = db.execute(
        text(f"""
            UPDATE rental_requests SET status = '{REQUEST_DECLINED}'
            WHERE listingid = :listing AND requestid <> :id
              AND status = '{REQUEST_PENDING}'
        """),
        {"listing": listing_id, "id": request_id},
    ).rowcount
    rental_id = db.execute(
        text(f"""
            INSERT INTO rentals (requestid, listingid, borrowerid, lenderid,
                                 starttime, endtime, status)
            VALUES (:request, :listing, :borrower, :lender, :start, :end, '{RENTAL_ACTIVE}')
            RETURNING rentalid
        """),
        {
            "request": request_id, "listing": listing_id, "borrower": borrower_id,
            "lender": user.userid, "start": start_time, "end": end_time,
        },
    ).scalar()
    db.execute(
        text(f"UPDATE listings SET status = '{LISTING_ACTIVE}' WHERE listingid = :listing"),
        {"listing": listing_id},
    )
    # Every request for this item is now handled (one approved, the rest declined),
    # so the owner's "X requested your item" alerts for it are cleared.
    db.execute(
        text("""
            DELETE FROM notifications
            WHERE userid = :owner
              AND requestid IN (SELECT requestid FROM rental_requests WHERE listingid = :listing)
        """),
        {"owner": user.userid, "listing": listing_id},
    )
    thread_id = create_chat_for_request(db, request_id)
    db.commit()

    return {
        "request_id": request_id,
        "status": REQUEST_APPROVED,
        "declined_count": declined,
        "rental_id": rental_id,
        "start_time": start_time.isoformat() + "Z",
        "end_time": end_time.isoformat() + "Z",
        "message": MSG_APPROVED,
        "thread_id": thread_id,
    }


# ---------- SCRUM-38: owner sees all pending requests ----------

def _iso(value) -> str:
    """Postgres gives a datetime, SQLite (tests) gives text. Return ISO text either way."""
    if hasattr(value, "isoformat"):
        return value.isoformat()
    return str(value).replace(" ", "T")


@router.get("/requests/incoming")
def incoming_requests(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """The logged-in owner's requests, grouped by listing (so they can be compared):
    - pending requests for items that are still available (with an Approve button), and
    - the approved request of each item that is rented out right now, with when the
      rental ends and the chat thread to talk to that borrower (SCRUM-54/55).
    Declined requests are left out. Newest first within each item."""
    rows = db.execute(
        text(f"""
            SELECT r.requestid, r.listingid, l.title, l.photourl, l.maxduration,
                   u.name, u.erp, r.status, r.requestedat,
                   rt.endtime,
                   (SELECT MAX(t.threadid) FROM chat_threads t
                     WHERE t.listingid = r.listingid AND t.borrowerid = r.borrowerid
                       AND COALESCE(t.isclosed, false) = false) AS threadid
            FROM rental_requests r
            JOIN listings l ON l.listingid = r.listingid
            JOIN users u ON u.userid = r.borrowerid
            LEFT JOIN rentals rt ON rt.requestid = r.requestid AND rt.status = '{RENTAL_ACTIVE}'
            WHERE l.userid = :owner
              AND (
                (r.status = '{REQUEST_PENDING}'
                   AND COALESCE(l.status, '{LISTING_AVAILABLE}') = '{LISTING_AVAILABLE}')
                OR
                (r.status = '{REQUEST_APPROVED}' AND l.status = '{LISTING_ACTIVE}')
              )
            ORDER BY l.title, r.listingid, r.requestedat DESC, r.requestid DESC
        """),
        {"owner": user.userid},
    ).fetchall()

    return [
        {
            "request_id": row[0],
            "listing_id": row[1],
            "listing_name": row[2],
            "listing_photo": row[3] or "",
            "max_duration": row[4] or 1,
            "borrower_name": row[5],
            "borrower_erp": row[6],
            "status": row[7],
            "requested_at": _iso(row[8]),
            # Only for an approved request (else null):
            "end_time": (_iso(row[9]) + "Z") if row[9] is not None else None,
            "thread_id": row[10],
        }
        for row in rows
    ]


# ---------- SCRUM-53: borrower sees the status of their requests ----------

@router.get("/requests/outgoing")
def outgoing_requests(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Everything the logged-in user has requested, newest first, with its status:
    pending / approved / declined. An approved one also has when the rental ends
    and the chat with the owner (SCRUM-54/55)."""
    rows = db.execute(
        text(f"""
            SELECT r.requestid, r.listingid, l.title, l.photourl,
                   o.name, r.status, r.requestedat,
                   rt.endtime,
                   (SELECT MAX(t.threadid) FROM chat_threads t
                     WHERE t.listingid = r.listingid AND t.borrowerid = r.borrowerid
                       AND COALESCE(t.isclosed, false) = false) AS threadid
            FROM rental_requests r
            JOIN listings l ON l.listingid = r.listingid
            JOIN users o ON o.userid = l.userid
            LEFT JOIN rentals rt ON rt.requestid = r.requestid AND rt.status = '{RENTAL_ACTIVE}'
            WHERE r.borrowerid = :me
            ORDER BY r.requestedat DESC, r.requestid DESC
        """),
        {"me": user.userid},
    ).fetchall()

    return [
        {
            "request_id": row[0],
            "listing_id": row[1],
            "listing_name": row[2],
            "listing_photo": row[3] or "",
            "owner_name": row[4],
            "status": row[5],  # pending / approved / declined
            "requested_at": _iso(row[6]),
            # Only for an approved request with an active rental (else null):
            "end_time": (_iso(row[7]) + "Z") if row[7] is not None else None,
            "thread_id": row[8] if row[5] == REQUEST_APPROVED else None,
        }
        for row in rows
    ]
