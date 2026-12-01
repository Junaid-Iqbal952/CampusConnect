"""
Tests for SCRUM-37: a borrower sends a rental request.
Run from the backend folder with:   pytest -v
"""
from models import Listing
from rental_requests import (
    MSG_ALREADY_REQUESTED,
    MSG_LISTING_NOT_FOUND,
    MSG_NOT_AVAILABLE,
    MSG_OWN_LISTING,
)
from tests.conftest import VALID_USER

OWNER = VALID_USER  # ERP 12345, "Ali Khan"
BORROWER = {**VALID_USER, "name": "Sara Ahmed", "erp": "23456", "email": "sara@khi.iba.edu.pk"}


def signup_and_login(client, person):
    client.post("/auth/signup", json=person)
    res = client.post(
        "/auth/login",
        json={"identifier": person["erp"], "password": person["password"], "device_id": "dev-" + person["erp"]},
    )
    assert res.status_code == 200
    body = res.json()
    return body["token"], body["user"]["userid"]


def auth(token):
    return {"Authorization": f"Bearer {token}"}


def add_listing(db, owner_id, title="Casio calculator", status="available"):
    listing = Listing(
        userid=owner_id, title=title, description="Works great", photourl="https://x/p.png",
        hourlyrate=20, condition="Good", maxduration=3, negotiable=True, campus="Main",
        status=status,
    )
    db.add(listing)
    db.commit()
    return listing.listingid


def setup(client, db):
    owner_token, owner_id = signup_and_login(client, OWNER)
    borrower_token, _ = signup_and_login(client, BORROWER)
    listing_id = add_listing(db, owner_id)
    return owner_token, borrower_token, listing_id


# ---------------- SCRUM-37: send a request ----------------

def test_borrower_can_request_a_listing(client, db_session):
    _, borrower, listing = setup(client, db_session)
    res = client.post(f"/listings/{listing}/request", headers=auth(borrower))
    assert res.status_code == 201
    assert res.json()["status"] == "pending"
    assert res.json()["request_id"]


def test_FR_3_2_cannot_request_own_listing(client, db_session):
    owner, _, listing = setup(client, db_session)
    res = client.post(f"/listings/{listing}/request", headers=auth(owner))
    assert res.status_code == 400
    assert res.json()["detail"] == MSG_OWN_LISTING


def test_cannot_request_same_item_twice(client, db_session):
    _, borrower, listing = setup(client, db_session)
    client.post(f"/listings/{listing}/request", headers=auth(borrower))
    res = client.post(f"/listings/{listing}/request", headers=auth(borrower))
    assert res.status_code == 409
    assert res.json()["detail"] == MSG_ALREADY_REQUESTED


def test_cannot_request_item_that_is_already_rented(client, db_session):
    _, owner_id = signup_and_login(client, OWNER)
    borrower, _ = signup_and_login(client, BORROWER)
    listing = add_listing(db_session, owner_id, status="active")
    res = client.post(f"/listings/{listing}/request", headers=auth(borrower))
    assert res.status_code == 409
    assert res.json()["detail"] == MSG_NOT_AVAILABLE


def test_request_for_missing_listing_is_404(client, db_session):
    _, borrower, _ = setup(client, db_session)
    res = client.post("/listings/9999/request", headers=auth(borrower))
    assert res.status_code == 404
    assert res.json()["detail"] == MSG_LISTING_NOT_FOUND


def test_must_be_logged_in_to_request(client, db_session):
    _, _, listing = setup(client, db_session)
    assert client.post(f"/listings/{listing}/request").status_code == 401


def test_request_status_for_borrower_before_and_after(client, db_session):
    _, borrower, listing = setup(client, db_session)
    before = client.get(f"/listings/{listing}/request-status", headers=auth(borrower)).json()
    assert before == {"is_owner": False, "already_requested": False, "listing_available": True}

    client.post(f"/listings/{listing}/request", headers=auth(borrower))
    after = client.get(f"/listings/{listing}/request-status", headers=auth(borrower)).json()
    assert after["already_requested"] is True


def test_request_status_for_owner(client, db_session):
    owner, _, listing = setup(client, db_session)
    res = client.get(f"/listings/{listing}/request-status", headers=auth(owner)).json()
    assert res["is_owner"] is True


# ---------------- SCRUM-39: owner approves one request ----------------

from sqlalchemy import text  # noqa: E402

from rental_requests import (  # noqa: E402
    MSG_ALREADY_APPROVED,
    MSG_NOT_PENDING,
    MSG_NOT_YOUR_LISTING,
    MSG_REQUEST_NOT_FOUND,
)

BORROWER_2 = {**VALID_USER, "name": "Bilal Raza", "erp": "34567", "email": "bilal@khi.iba.edu.pk"}


def send(client, token, listing):
    res = client.post(f"/listings/{listing}/request", headers=auth(token))
    assert res.status_code == 201
    return res.json()["request_id"]


def status_of(db, request_id):
    db.expire_all()
    return db.execute(
        text("SELECT status FROM rental_requests WHERE requestid = :id"), {"id": request_id}
    ).scalar()


def two_requests(client, db):
    owner, borrower, listing = setup(client, db)
    borrower_2, _ = signup_and_login(client, BORROWER_2)
    first = send(client, borrower, listing)
    second = send(client, borrower_2, listing)
    return owner, borrower, borrower_2, listing, first, second


def test_owner_approves_one_and_others_are_declined(client, db_session):
    owner, _, _, _, first, second = two_requests(client, db_session)

    res = client.post(f"/requests/{first}/approve", headers=auth(owner))
    assert res.status_code == 200
    assert res.json()["status"] == "approved"
    assert res.json()["declined_count"] == 1

    assert status_of(db_session, first) == "approved"
    assert status_of(db_session, second) == "declined"


def test_requests_for_other_listings_are_not_touched(client, db_session):
    owner, borrower, _, _, first, _ = two_requests(client, db_session)
    owner_id = client.get("/auth/me", headers=auth(owner)).json()["userid"]
    other_listing = add_listing(db_session, owner_id, title="Umbrella")
    other_request = send(client, borrower, other_listing)

    client.post(f"/requests/{first}/approve", headers=auth(owner))
    assert status_of(db_session, other_request) == "pending"


def test_only_the_owner_can_approve(client, db_session):
    _, borrower, _, _, first, _ = two_requests(client, db_session)
    res = client.post(f"/requests/{first}/approve", headers=auth(borrower))
    assert res.status_code == 403
    assert res.json()["detail"] == MSG_NOT_YOUR_LISTING
    assert status_of(db_session, first) == "pending"


def test_cannot_approve_twice_or_approve_a_declined_request(client, db_session):
    owner, _, _, _, first, second = two_requests(client, db_session)
    client.post(f"/requests/{first}/approve", headers=auth(owner))

    again = client.post(f"/requests/{first}/approve", headers=auth(owner))
    assert again.status_code == 409
    assert again.json()["detail"] == MSG_NOT_PENDING

    declined = client.post(f"/requests/{second}/approve", headers=auth(owner))
    assert declined.status_code == 409
    assert declined.json()["detail"] == MSG_NOT_PENDING


def test_cannot_approve_a_second_borrower_after_one_is_approved(client, db_session):
    # A new request arrives after approval (listing is still "available" until
    # SCRUM-49 marks it Active); the owner must not approve two people.
    owner, _, _, listing, first, _ = two_requests(client, db_session)
    client.post(f"/requests/{first}/approve", headers=auth(owner))
    late_borrower = {**VALID_USER, "name": "Late", "erp": "45678", "email": "late@khi.iba.edu.pk"}
    late_token, _ = signup_and_login(client, late_borrower)
    late = send(client, late_token, listing)

    res = client.post(f"/requests/{late}/approve", headers=auth(owner))
    assert res.status_code == 409
    assert res.json()["detail"] == MSG_ALREADY_APPROVED


def test_approve_missing_request_is_404(client, db_session):
    owner, _, _ = setup(client, db_session)
    res = client.post("/requests/9999/approve", headers=auth(owner))
    assert res.status_code == 404
    assert res.json()["detail"] == MSG_REQUEST_NOT_FOUND


def test_must_be_logged_in_to_approve(client, db_session):
    _, _, _, _, first, _ = two_requests(client, db_session)
    assert client.post(f"/requests/{first}/approve").status_code == 401
