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
from typing import Optional
from fastapi import Query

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
RENTAL_OVERDUE = "overdue"
RENTAL_COMPLETE = "complete"

# SCRUM-70: a pending request with no reply for this long expires. It is worked
# out when requests are read (no scheduler, no database change): the row stays
# "pending" in the table, but the API reports it as "expired", the owner no
# longer sees it, and the borrower can request the item again.
REQUEST_EXPIRY_DAYS = 3
STATUS_EXPIRED = "expired"  # only in API responses, not a database value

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
MSG_EXPIRED = f"This request expired after {REQUEST_EXPIRY_DAYS} days with no reply"
MSG_NOT_YOUR_RENTAL = "Only the item's owner can close the rental"
MSG_NO_OPEN_RENTAL = "This rental is already closed"
MSG_RETURNED_EARLY = "Marked as returned. {item} is available to rent again"
MSG_COLLECTED = "Rental closed. {item} is available to rent again"


def _expiry_cutoff() -> datetime:
    """Pending requests sent before this time have expired (UTC, like the database)."""
    now = datetime.now(timezone.utc).replace(tzinfo=None, microsecond=0)
    return now - timedelta(days=REQUEST_EXPIRY_DAYS)


def _as_datetime(value):
    """Postgres gives a datetime, SQLite (tests) gives text."""
    if value is None or isinstance(value, datetime):
        return value
    return datetime.fromisoformat(str(value).replace("T", " ").replace("Z", ""))


def _is_expired(status_value, requested_at) -> bool:
    requested = _as_datetime(requested_at)
    return (
        status_value == REQUEST_PENDING
        and requested is not None
        and requested < _expiry_cutoff()
    )


def _expires_at(requested_at):
    """When a pending request expires, as ISO text in UTC ("...Z")."""
    requested = _as_datetime(requested_at)
    if requested is None:
        return None
    return (requested + timedelta(days=REQUEST_EXPIRY_DAYS)).isoformat() + "Z"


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
              AND status = '{REQUEST_PENDING}' AND requestedat >= :cutoff
        """),
        {"listing": listing_id, "borrower": borrower_id, "cutoff": _expiry_cutoff()},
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
        text("SELECT listingid, status, requestedat FROM rental_requests WHERE requestid = :id"),
        {"id": request_id},
    ).fetchone()
    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=MSG_REQUEST_NOT_FOUND)
    listing_id, request_status_value = row[0], row[1]
    request_expired = _is_expired(row[1], row[2])

    listing = _get_listing_or_404(db, listing_id)
    if listing.userid != user.userid:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=MSG_NOT_YOUR_LISTING)
    if request_status_value != REQUEST_PENDING:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_NOT_PENDING)
    if request_expired:  # SCRUM-70
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_EXPIRED)
    if (listing.status or LISTING_AVAILABLE) != LISTING_AVAILABLE:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_NOT_AVAILABLE)

    # A finished rental (SCRUM-41/43) doesn't count: the item can be rented again.
    already_approved = db.execute(
        text(f"""
            SELECT r.requestid FROM rental_requests r
            JOIN rentals rt ON rt.requestid = r.requestid
            WHERE r.listingid = :listing AND r.status = '{REQUEST_APPROVED}'
              AND rt.status IN ('{RENTAL_ACTIVE}', '{RENTAL_OVERDUE}')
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
              AND status = '{REQUEST_PENDING}' AND requestedat >= :cutoff
        """),
        {"listing": listing_id, "id": request_id, "cutoff": _expiry_cutoff()},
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


# ---------- SCRUM-41 + SCRUM-43: the lender closes the rental ----------

@router.post("/requests/{request_id}/complete")
def complete_rental(
    request_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """The owner confirms they have the item back.
    SCRUM-41: before the end time ("Returned early") the countdown stops and the
              rental's end time becomes now, so history shows when it really ended.
    SCRUM-43: after the end time ("Item collected") it just closes the rental.
    Either way, in one transaction: the rental becomes complete and the listing
    goes back to available (back in the feed, can be requested again)."""
    row = db.execute(
        text("SELECT listingid, borrowerid FROM rental_requests WHERE requestid = :id"),
        {"id": request_id},
    ).fetchone()
    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=MSG_REQUEST_NOT_FOUND)
    listing = _get_listing_or_404(db, row[0])
    borrower_id = row[1]
    if listing.userid != user.userid:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=MSG_NOT_YOUR_RENTAL)

    rental = db.execute(
        text(f"""
            SELECT rentalid, endtime FROM rentals
            WHERE requestid = :id AND status IN ('{RENTAL_ACTIVE}', '{RENTAL_OVERDUE}')
        """),
        {"id": request_id},
    ).fetchone()
    if rental is None:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=MSG_NO_OPEN_RENTAL)
    rental_id, end_time = rental[0], rental[1]

    now = datetime.now(timezone.utc).replace(tzinfo=None, microsecond=0)
    if isinstance(end_time, str):  # SQLite (tests) gives text
        end_time = datetime.fromisoformat(end_time)
    returned_early = end_time is not None and now < end_time

    if returned_early:
        db.execute(
            text(f"UPDATE rentals SET status = '{RENTAL_COMPLETE}', endtime = :now WHERE rentalid = :id"),
            {"now": now, "id": rental_id},
        )
    else:
        db.execute(
            text(f"UPDATE rentals SET status = '{RENTAL_COMPLETE}' WHERE rentalid = :id"),
            {"id": rental_id},
        )
    db.execute(
        text(f"UPDATE listings SET status = '{LISTING_AVAILABLE}' WHERE listingid = :listing"),
        {"listing": listing.listingid},
    )
    db.execute(
        text("""
            UPDATE chat_threads SET isclosed = :closed
            WHERE listingid = :listing AND borrowerid = :borrower
        """),
        {"closed": True, "listing": listing.listingid, "borrower": borrower_id},
    )
    db.commit()

    message = MSG_RETURNED_EARLY if returned_early else MSG_COLLECTED
    return {
        "request_id": request_id,
        "rental_id": rental_id,
        "rental_status": RENTAL_COMPLETE,
        "returned_early": returned_early,
        "listing_status": LISTING_AVAILABLE,
        "message": message.format(item=listing.title),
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
            LEFT JOIN rentals rt ON rt.requestid = r.requestid
                 AND rt.status IN ('{RENTAL_ACTIVE}', '{RENTAL_OVERDUE}')
            WHERE l.userid = :owner
              AND (
                (r.status = '{REQUEST_PENDING}' AND r.requestedat >= :cutoff
                   AND COALESCE(l.status, '{LISTING_AVAILABLE}') = '{LISTING_AVAILABLE}')
                OR
                (r.status = '{REQUEST_APPROVED}' AND l.status = '{LISTING_ACTIVE}')
              )
            ORDER BY l.title, r.listingid, r.requestedat DESC, r.requestid DESC
        """),
        {"owner": user.userid, "cutoff": _expiry_cutoff()},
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
            # SCRUM-70: pending only; it disappears after this time
            "expires_at": _expires_at(row[8]) if row[7] == REQUEST_PENDING else None,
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
                   CASE WHEN rt.status IN ('{RENTAL_ACTIVE}', '{RENTAL_OVERDUE}')
                        THEN rt.endtime END AS endtime,
                   (SELECT MAX(t.threadid) FROM chat_threads t
                     WHERE t.listingid = r.listingid AND t.borrowerid = r.borrowerid
                       AND COALESCE(t.isclosed, false) = false) AS threadid,
                   rt.status AS rentalstatus
            FROM rental_requests r
            JOIN listings l ON l.listingid = r.listingid
            JOIN users o ON o.userid = l.userid
            LEFT JOIN rentals rt ON rt.requestid = r.requestid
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
            # pending / approved / declined, or "expired" (SCRUM-70: no reply in 3 days)
            "status": STATUS_EXPIRED if _is_expired(row[5], row[6]) else row[5],
            "expires_at": (
                _expires_at(row[6])
                if row[5] == REQUEST_PENDING and not _is_expired(row[5], row[6])
                else None
            ),
            "requested_at": _iso(row[6]),
            # Only for an approved request with an active rental (else null):
            "end_time": (_iso(row[7]) + "Z") if row[7] is not None else None,
            "thread_id": row[8] if row[5] == REQUEST_APPROVED else None,
            # SCRUM-41/43: "complete" once the owner has the item back (else active/overdue/null)
            "rental_status": row[9],
        }
        for row in rows
    ]


@router.get("/history/borrowed")
def borrowed_history(
    include_active: bool = Query(default=False),
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    History of items the logged-in user has borrowed, with item & rental details.
    By default returns past/completed/overdue rentals; set include_active=true to include active ones.
    """
    status_filter = "" if include_active else "AND rt.status <> 'active'"

    rows = db.execute(
        text(f"""
            SELECT rt.rentalid, rt.listingid, l.title, l.photourl, l.campus,
                   l.hourlyrate, l.condition,
                   o.userid AS owner_id, o.name AS owner_name, o.erp AS owner_erp,
                   rt.starttime, rt.endtime, rt.status,
                   EXISTS (
                       SELECT 1 FROM reviews 
                       WHERE reviews.rentalid = rt.rentalid 
                       AND reviews.reviewerid = :me
                   ) AS has_rated
            FROM rentals rt
            JOIN listings l ON l.listingid = rt.listingid
            JOIN users o ON o.userid = rt.lenderid
            WHERE rt.borrowerid = :me
              {status_filter}
            ORDER BY COALESCE(rt.endtime, rt.starttime) DESC, rt.rentalid DESC
        """),
        {"me": user.userid},
    ).fetchall()

    return {
        "data": {
            "items": [
                {
                    "rental_id": r[0],
                    "listing_id": r[1],
                    "listing_name": r[2],
                    "listing_photo": r[3] or "",
                    "campus": r[4],
                    "hourly_rate": float(r[5]) if r[5] is not None else 0.0,
                    "condition": r[6] or "Not specified",
                    "owner_id": r[7],
                    "owner_name": r[8],
                    "owner_erp": r[9],
                    "start_time": _iso(r[10]) + "Z" if r[10] else None,
                    "end_time": _iso(r[11]) + "Z" if r[11] else None,
                    "status": r[12] or "complete",
                    "has_rated": r[13],  # <-- NEW
                }
                for r in rows
            ]
        }
    }

@router.get("/history/all")
def all_history(
    category: Optional[str] = Query(default=None),  # borrowed | lent | listing | request
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Combined chronological activity history for the logged-in user:
    - Items borrowed (as borrower in rentals)
    - Items lent out (as lender in rentals)
    - Listings posted by the user
    - Rental requests submitted by the user
    """
    events = []

    # 1. Borrowed rentals
    borrowed_rows = db.execute(
        text("""
            SELECT rt.rentalid, l.title, l.photourl, rt.status,
                   COALESCE(rt.endtime, rt.starttime) AS event_time,
                   rt.starttime, rt.endtime, o.name AS owner_name, l.hourlyrate
            FROM rentals rt
            JOIN listings l ON l.listingid = rt.listingid
            JOIN users o ON o.userid = rt.lenderid
            WHERE rt.borrowerid = :me
        """),
        {"me": user.userid},
    ).fetchall()
    for r in borrowed_rows:
        events.append({
            "id": f"borrowed_{r[0]}",
            "category": "borrowed",
            "title": r[1],
            "subtitle": f"Borrowed from {r[7]}",
            "photo_url": r[2] or "",
            "status": r[3] or "complete",
            "hourly_rate": float(r[8]) if r[8] is not None else None,
            "start_time": _iso(r[5]) + "Z" if r[5] else None,
            "end_time": _iso(r[6]) + "Z" if r[6] else None,
            "timestamp": _iso(r[4]),
        })

    # 2. Lent rentals
    lent_rows = db.execute(
        text("""
            SELECT rt.rentalid, l.title, l.photourl, rt.status,
                   COALESCE(rt.endtime, rt.starttime) AS event_time,
                   rt.starttime, rt.endtime, b.name AS borrower_name, l.hourlyrate
            FROM rentals rt
            JOIN listings l ON l.listingid = rt.listingid
            JOIN users b ON b.userid = rt.borrowerid
            WHERE rt.lenderid = :me
        """),
        {"me": user.userid},
    ).fetchall()
    for r in lent_rows:
        events.append({
            "id": f"lent_{r[0]}",
            "category": "lent",
            "title": r[1],
            "subtitle": f"Rented out to {r[7]}",
            "photo_url": r[2] or "",
            "status": r[3] or "complete",
            "hourly_rate": float(r[8]) if r[8] is not None else None,
            "start_time": _iso(r[5]) + "Z" if r[5] else None,
            "end_time": _iso(r[6]) + "Z" if r[6] else None,
            "timestamp": _iso(r[4]),
        })

    # 3. Listings posted
    listing_rows = db.execute(
        text("""
            SELECT l.listingid, l.title, l.photourl, l.status, l.postedat, l.campus, l.hourlyrate
            FROM listings l
            WHERE l.userid = :me
        """),
        {"me": user.userid},
    ).fetchall()
    for r in listing_rows:
        events.append({
            "id": f"listing_{r[0]}",
            "category": "listing",
            "title": r[1],
            "subtitle": f"Posted listing ({r[5]} Campus)",
            "photo_url": r[2] or "",
            "status": r[3] or "available",
            "hourly_rate": float(r[6]) if r[6] is not None else None,
            "start_time": None,
            "end_time": None,
            "timestamp": _iso(r[4]),
        })

    # 4. Rental requests made
    request_rows = db.execute(
        text("""
            SELECT rr.requestid, l.title, l.photourl, rr.status, rr.requestedat, o.name AS owner_name
            FROM rental_requests rr
            JOIN listings l ON l.listingid = rr.listingid
            JOIN users o ON o.userid = l.userid
            WHERE rr.borrowerid = :me
        """),
        {"me": user.userid},
    ).fetchall()
    for r in request_rows:
        events.append({
            "id": f"request_{r[0]}",
            "category": "request",
            "title": r[1],
            "subtitle": f"Requested from {r[5]}",
            "photo_url": r[2] or "",
            "status": r[3] or "pending",
            "hourly_rate": None,
            "start_time": None,
            "end_time": None,
            "timestamp": _iso(r[4]),
        })

    if category and category.lower() != "all":
        cat_lower = category.strip().lower()
        events = [e for e in events if e["category"] == cat_lower]

    events.sort(key=lambda e: e["timestamp"] or "", reverse=True)
    return {"data": {"items": events}}