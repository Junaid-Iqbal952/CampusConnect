from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import text
from sqlalchemy.orm import Session

from database import get_db
from models import User
from rental_requests import _iso
from session import get_current_user

router = APIRouter(tags=["notifications"])


@router.get("/notifications")
def list_notifications(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Alerts for the logged-in owner, newest first."""
    rows = db.execute(
        text("""
            SELECT n.notificationid, n.requestid, r.listingid, l.title, u.name, n.createdat
            FROM notifications n
            JOIN rental_requests r ON r.requestid = n.requestid
            JOIN listings l ON l.listingid = r.listingid
            JOIN users u ON u.userid = r.borrowerid
            WHERE n.userid = :me
            ORDER BY n.createdat DESC, n.notificationid DESC
        """),
        {"me": user.userid},
    ).fetchall()
    return [
        {
            "notification_id": row[0],
            "request_id": row[1],
            "listing_id": row[2],
            "listing_name": row[3],
            "borrower_name": row[4],
            "created_at": _iso(row[5]),
        }
        for row in rows
    ]


@router.delete("/notifications/{notification_id}")
def delete_notification(
    notification_id: int,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Remove one alert (the cross, or tapping it). Only your own."""
    deleted = db.execute(
        text("DELETE FROM notifications WHERE notificationid = :id AND userid = :me"),
        {"id": notification_id, "me": user.userid},
    ).rowcount
    db.commit()
    if deleted == 0:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Notification not found")
    return {"message": "Notification removed"}