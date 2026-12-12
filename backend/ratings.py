from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel
from sqlalchemy.orm import Session
from sqlalchemy import text

from database import get_db
from models import User, Rental
from session import get_current_user

router = APIRouter(tags=["ratings"])

class RatingRequest(BaseModel):
    stars: int
    comment: str = ""
    is_anonymous: bool = False

@router.post("/listings/{listing_id}/ratings", status_code=status.HTTP_201_CREATED)
def submit_rating(
    listing_id: int,
    body: RatingRequest,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if body.stars < 1 or body.stars > 5:
        raise HTTPException(status_code=400, detail="Stars must be between 1 and 5")

    # 1. Find the completed rental for this listing where the current user is a participant
    rental = db.execute(
        text("""
            SELECT rentalid, borrowerid, lenderid 
            FROM rentals 
            WHERE listingid = :listingid 
              AND status = 'complete'
              AND (borrowerid = :uid OR lenderid = :uid)
            ORDER BY rentalid DESC
            LIMIT 1
        """),
        {"listingid": listing_id, "uid": user.userid}
    ).fetchone()

    if not rental:
        raise HTTPException(status_code=403, detail="No completed rental found for this listing")

    rentalid, borrowerid, lenderid = rental

    # 2. Determine who is the reviewer and who is being reviewed
    if user.userid == borrowerid:
        reviewee_id = lenderid
    elif user.userid == lenderid:
        reviewee_id = borrowerid
    else:
        raise HTTPException(status_code=403, detail="Not allowed")

    # 3. Check if already rated
    existing = db.execute(
        text("SELECT reviewid FROM reviews WHERE rentalid = :rentalid AND reviewerid = :uid"),
        {"rentalid": rentalid, "uid": user.userid}
    ).fetchone()

    if existing:
        raise HTTPException(status_code=409, detail="You already rated this rental")

    # 4. Insert the review
    db.execute(
        text("""
            INSERT INTO reviews (rentalid, reviewerid, revieweeid, stars, comment, isanonymous, submittedat)
            VALUES (:rentalid, :reviewerid, :revieweeid, :stars, :comment, :isanonymous, NOW())
        """),
        {
            "rentalid": rentalid,
            "reviewerid": user.userid,
            "revieweeid": reviewee_id,
            "stars": body.stars,
            "comment": body.comment,
            "isanonymous": body.is_anonymous,
        }
    )

    # 5. Recalculate the reviewee's aggregate rating
    avg_result = db.execute(
        text("SELECT AVG(stars) FROM reviews WHERE revieweeid = :revieweeid"),
        {"revieweeid": reviewee_id}
    ).scalar()

    if avg_result is not None:
        db.execute(
            text("UPDATE users SET aggregaterating = :rating WHERE userid = :uid"),
            {"rating": round(float(avg_result), 2), "uid": reviewee_id}
        )

    db.commit()
    return {"message": "Rating submitted successfully"}