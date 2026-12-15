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

from datetime import datetime, timedelta, timezone  # noqa: E402

from sqlalchemy import text  # noqa: E402

from rental_requests import (  # noqa: E402
    MSG_NOT_PENDING,
    MSG_NOT_YOUR_LISTING,
    MSG_REQUEST_NOT_FOUND,
)

BORROWER_2 = {**VALID_USER, "name": "Bilal Raza", "erp": "34567", "email": "bilal@khi.iba.edu.pk"}


def in_hours(hours):
    """An end time `hours` from now, as the app sends it (UTC, ISO text)."""
    return (datetime.now(timezone.utc) + timedelta(hours=hours)).isoformat()


def approve(client, token, request_id, end_time=None):
    return client.post(
        f"/requests/{request_id}/approve",
        json={"end_time": end_time or in_hours(24)},
        headers=auth(token) if token else {},
    )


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

    res = approve(client, owner, first)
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

    approve(client, owner, first)
    assert status_of(db_session, other_request) == "pending"


def test_only_the_owner_can_approve(client, db_session):
    _, borrower, _, _, first, _ = two_requests(client, db_session)
    res = approve(client, borrower, first)
    assert res.status_code == 403
    assert res.json()["detail"] == MSG_NOT_YOUR_LISTING
    assert status_of(db_session, first) == "pending"


def test_cannot_approve_twice_or_approve_a_declined_request(client, db_session):
    owner, _, _, _, first, second = two_requests(client, db_session)
    approve(client, owner, first)

    again = approve(client, owner, first)
    assert again.status_code == 409
    assert again.json()["detail"] == MSG_NOT_PENDING

    declined = approve(client, owner, second)
    assert declined.status_code == 409
    assert declined.json()["detail"] == MSG_NOT_PENDING


def test_after_approval_no_one_else_can_request(client, db_session):
    # SCRUM-49: the listing is Active now, so a late borrower is turned away.
    owner, _, _, listing, first, _ = two_requests(client, db_session)
    approve(client, owner, first)
    late_borrower = {**VALID_USER, "name": "Late", "erp": "45678", "email": "late@khi.iba.edu.pk"}
    late_token, _ = signup_and_login(client, late_borrower)

    res = client.post(f"/listings/{listing}/request", headers=auth(late_token))
    assert res.status_code == 409
    assert res.json()["detail"] == MSG_NOT_AVAILABLE


def test_approve_missing_request_is_404(client, db_session):
    owner, _, _ = setup(client, db_session)
    res = approve(client, owner, 9999)
    assert res.status_code == 404
    assert res.json()["detail"] == MSG_REQUEST_NOT_FOUND


def test_must_be_logged_in_to_approve(client, db_session):
    _, _, _, _, first, _ = two_requests(client, db_session)
    assert approve(client, None, first).status_code == 401


# ---------------- SCRUM-49: mark Active with an end date ----------------

from rental_requests import MSG_END_IN_PAST, MSG_END_TOO_LATE  # noqa: E402


def rental_rows(db):
    db.expire_all()
    return db.execute(
        text("SELECT requestid, listingid, borrowerid, lenderid, starttime, endtime, status FROM rentals")
    ).fetchall()


def listing_status(db, listing_id):
    db.expire_all()
    return db.execute(
        text("SELECT status FROM listings WHERE listingid = :id"), {"id": listing_id}
    ).scalar()


def as_datetime(value):
    return value if isinstance(value, datetime) else datetime.fromisoformat(str(value))


def test_approval_creates_an_active_rental_with_the_end_time(client, db_session):
    owner, borrower, _, listing, first, _ = two_requests(client, db_session)
    owner_id = client.get("/auth/me", headers=auth(owner)).json()["userid"]
    borrower_id = client.get("/auth/me", headers=auth(borrower)).json()["userid"]

    res = approve(client, owner, first, in_hours(48))
    assert res.status_code == 200
    body = res.json()
    assert body["rental_id"]
    assert body["end_time"].endswith("Z")

    rows = rental_rows(db_session)
    assert len(rows) == 1
    request_id, listing_id, b_id, l_id, start, end, status = rows[0]
    assert (request_id, listing_id, b_id, l_id, status) == (first, listing, borrower_id, owner_id, "active")
    hours = (as_datetime(end) - as_datetime(start)).total_seconds() / 3600
    assert 47.9 < hours < 48.1


def test_listing_becomes_active_and_leaves_the_feed(client, db_session):
    owner, borrower, _, listing, first, _ = two_requests(client, db_session)
    assert any(item["id"] == listing for item in client.get("/listings").json()["data"]["items"])

    approve(client, owner, first)

    assert listing_status(db_session, listing) == "active"
    assert not any(item["id"] == listing for item in client.get("/listings").json()["data"]["items"])
    status = client.get(f"/listings/{listing}/request-status", headers=auth(borrower)).json()
    assert status["listing_available"] is False


def test_end_time_in_the_past_is_rejected_and_nothing_changes(client, db_session):
    owner, _, _, listing, first, second = two_requests(client, db_session)
    res = approve(client, owner, first, in_hours(-1))
    assert res.status_code == 400
    assert res.json()["detail"] == MSG_END_IN_PAST

    assert status_of(db_session, first) == "pending"
    assert status_of(db_session, second) == "pending"
    assert rental_rows(db_session) == []
    assert listing_status(db_session, listing) == "available"


def test_end_time_beyond_max_duration_is_rejected(client, db_session):
    # add_listing() uses maxduration = 3 days
    owner, _, _, _, first, _ = two_requests(client, db_session)
    res = approve(client, owner, first, in_hours(3 * 24 + 2))
    assert res.status_code == 400
    assert res.json()["detail"] == MSG_END_TOO_LATE.format(days=3)
    assert rental_rows(db_session) == []


def test_exactly_max_duration_is_allowed(client, db_session):
    owner, _, _, _, first, _ = two_requests(client, db_session)
    assert approve(client, owner, first, in_hours(3 * 24 - 0.05)).status_code == 200


def test_local_time_zone_is_converted_to_utc(client, db_session):
    # The app may send Pakistan time (+05:00); it must be stored as UTC.
    owner, _, _, _, first, _ = two_requests(client, db_session)
    karachi = timezone(timedelta(hours=5))
    end_local = (datetime.now(karachi) + timedelta(hours=10)).replace(microsecond=0)

    approve(client, owner, first, end_local.isoformat())

    stored_end = as_datetime(rental_rows(db_session)[0][5])
    expected_utc = end_local.astimezone(timezone.utc).replace(tzinfo=None)
    assert abs((stored_end - expected_utc).total_seconds()) < 2


def test_end_time_is_required(client, db_session):
    owner, _, _, _, first, _ = two_requests(client, db_session)
    res = client.post(f"/requests/{first}/approve", json={}, headers=auth(owner))
    assert res.status_code == 422


# ---------------- SCRUM-38: owner sees all pending requests ----------------

def incoming(client, token):
    res = client.get("/requests/incoming", headers=auth(token))
    assert res.status_code == 200
    return res.json()


def test_owner_sees_all_pending_requests_with_details(client, db_session):
    owner, _, _, listing, first, second = two_requests(client, db_session)
    items = incoming(client, owner)

    assert len(items) == 2
    assert {i["borrower_name"] for i in items} == {"Sara Ahmed", "Bilal Raza"}
    assert set(items[0]) == {
        "request_id", "listing_id", "listing_name", "listing_photo", "max_duration",
        "borrower_name", "borrower_erp", "status", "requested_at", "end_time", "thread_id",
        "expires_at",
    }
    assert items[0]["listing_id"] == listing
    assert items[0]["listing_name"] == "Casio calculator"
    assert items[0]["max_duration"] == 3
    assert items[0]["status"] == "pending"
    assert "T" in items[0]["requested_at"]
    assert items[0]["request_id"] == second  # newest first


def test_requests_are_grouped_by_listing(client, db_session):
    owner, borrower, borrower_2, listing, _, _ = two_requests(client, db_session)
    owner_id = client.get("/auth/me", headers=auth(owner)).json()["userid"]
    other = add_listing(db_session, owner_id, title="Arduino kit")
    send(client, borrower, other)

    names = [i["listing_name"] for i in incoming(client, owner)]
    assert names == ["Arduino kit", "Casio calculator", "Casio calculator"]


def test_owner_only_sees_requests_for_their_own_listings(client, db_session):
    owner, borrower, _, _, _, _ = two_requests(client, db_session)
    borrower_id = client.get("/auth/me", headers=auth(borrower)).json()["userid"]
    theirs = add_listing(db_session, borrower_id, title="Umbrella")
    send(client, owner, theirs)

    assert [i["listing_name"] for i in incoming(client, owner)] == ["Casio calculator", "Casio calculator"]
    assert [i["listing_name"] for i in incoming(client, borrower)] == ["Umbrella"]


def test_approved_request_stays_with_chat_and_end_time_declined_leave(client, db_session):
    owner, _, _, listing, first, second = two_requests(client, db_session)
    approve(client, owner, first, in_hours(30))

    items = incoming(client, owner)
    assert len(items) == 1  # the declined request is gone
    item = items[0]
    assert item["request_id"] == first
    assert item["status"] == "approved"
    assert item["borrower_name"] == "Sara Ahmed"
    assert item["end_time"].endswith("Z")
    assert item["thread_id"]  # the chat Ayesha's code opened on approve

    # It is the chat between the owner and this borrower about this item.
    thread = db_session.execute(
        text("SELECT listingid, borrowerid FROM chat_threads WHERE threadid = :t"),
        {"t": item["thread_id"]},
    ).fetchone()
    borrower_id = db_session.execute(
        text("SELECT borrowerid FROM rental_requests WHERE requestid = :r"), {"r": first}
    ).scalar()
    assert tuple(thread) == (listing, borrower_id)


def test_pending_requests_have_no_chat_or_end_time(client, db_session):
    owner, _, _, _, _, _ = two_requests(client, db_session)
    for item in incoming(client, owner):
        assert item["status"] == "pending"
        assert item["end_time"] is None
        assert item["thread_id"] is None


def test_no_requests_gives_empty_list(client, db_session):
    owner, _, _ = setup(client, db_session)
    assert incoming(client, owner) == []


def test_must_be_logged_in_to_see_requests(client):
    assert client.get("/requests/incoming").status_code == 401


def owner_alert_count(db, owner_token, client):
    owner_id = client.get("/auth/me", headers=auth(owner_token)).json()["userid"]
    db.expire_all()
    return db.execute(
        text("SELECT COUNT(*) FROM notifications WHERE userid = :o"), {"o": owner_id}
    ).scalar()


def test_approving_clears_the_owners_request_alerts_for_that_item(client, db_session):
    owner, borrower, _, listing, first, _ = two_requests(client, db_session)
    owner_id = client.get("/auth/me", headers=auth(owner)).json()["userid"]
    other = add_listing(db_session, owner_id, title="Arduino kit")
    send(client, borrower, other)
    assert owner_alert_count(db_session, owner, client) == 3  # 2 for this item, 1 for the other

    approve(client, owner, first)

    # This item's alerts are gone; the other item's alert stays.
    assert owner_alert_count(db_session, owner, client) == 1
    assert len(client.get("/notifications", headers=auth(owner)).json()) == 1


# ---------------- SCRUM-53: borrower sees the status of their requests ----------------

def outgoing(client, token):
    res = client.get("/requests/outgoing", headers=auth(token))
    assert res.status_code == 200
    return res.json()


def test_borrower_sees_pending_request_with_details(client, db_session):
    _, borrower, listing = setup(client, db_session)
    request_id = send(client, borrower, listing)

    items = outgoing(client, borrower)
    assert len(items) == 1
    item = items[0]
    assert set(item) == {
        "request_id", "listing_id", "listing_name", "listing_photo", "owner_name",
        "status", "requested_at", "end_time", "thread_id", "rental_status", "expires_at",
    }
    assert item["request_id"] == request_id
    assert item["listing_name"] == "Casio calculator"
    assert item["owner_name"] == "Ali Khan"
    assert item["status"] == "pending"
    assert item["end_time"] is None and item["thread_id"] is None
    assert item["rental_status"] is None  # not approved, so no rental yet


def test_accepted_and_rejected_show_for_each_borrower(client, db_session):
    owner, borrower, borrower_2, _, first, second = two_requests(client, db_session)
    approve(client, owner, first, in_hours(30))

    accepted = outgoing(client, borrower)[0]
    assert accepted["status"] == "approved"
    assert accepted["end_time"].endswith("Z")
    assert accepted["thread_id"]  # the chat with the owner

    rejected = outgoing(client, borrower_2)[0]
    assert rejected["request_id"] == second
    assert rejected["status"] == "declined"
    assert rejected["end_time"] is None and rejected["thread_id"] is None


def test_requests_are_newest_first_and_only_mine(client, db_session):
    owner, borrower, _, listing, _, _ = two_requests(client, db_session)
    owner_id = client.get("/auth/me", headers=auth(owner)).json()["userid"]
    newer = add_listing(db_session, owner_id, title="Arduino kit")
    send(client, borrower, newer)

    names = [i["listing_name"] for i in outgoing(client, borrower)]
    assert names == ["Arduino kit", "Casio calculator"]
    assert outgoing(client, owner) == []  # the owner requested nothing


def test_must_be_logged_in_to_see_my_requests(client):
    assert client.get("/requests/outgoing").status_code == 401


# ---------------- SCRUM-41 + SCRUM-43: the lender closes the rental ----------------

def complete(client, token, request_id):
    return client.post(f"/requests/{request_id}/complete", headers=auth(token) if token else {})


def rented_out(client, db, end_time=None):
    """Owner approves the borrower's request: the item is rented out (Active)."""
    owner, borrower, listing = setup(client, db)
    request_id = send(client, borrower, listing)
    assert approve(client, owner, request_id, end_time).status_code == 200
    return owner, borrower, listing, request_id


def end_rental_in_the_past(db, request_id, hours_ago=2):
    """Pretend the end time already passed (approve only accepts future times)."""
    past = datetime.now(timezone.utc).replace(tzinfo=None) - timedelta(hours=hours_ago)
    db.execute(text("UPDATE rentals SET endtime = :t WHERE requestid = :id"), {"t": past, "id": request_id})
    db.commit()


def test_SCRUM_43_item_collected_after_the_end_time(client, db_session):
    owner, _, listing, request_id = rented_out(client, db_session)
    end_rental_in_the_past(db_session, request_id)

    res = complete(client, owner, request_id)
    assert res.status_code == 200
    assert res.json()["returned_early"] is False
    assert "available to rent again" in res.json()["message"]

    rental = rental_rows(db_session)[0]
    assert rental[6] == "complete"
    assert listing_status(db_session, listing) == "available"


def test_SCRUM_41_returned_early_stops_the_rental_now(client, db_session):
    owner, _, listing, request_id = rented_out(client, db_session, in_hours(24))

    res = complete(client, owner, request_id)
    assert res.status_code == 200
    assert res.json()["returned_early"] is True
    assert res.json()["message"].startswith("Marked as returned")

    rental = rental_rows(db_session)[0]
    assert rental[6] == "complete"
    # The end time is now "when it was returned", not tomorrow.
    end = as_datetime(rental[5])
    assert end <= datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(seconds=5)
    assert listing_status(db_session, listing) == "available"


def test_closed_rental_leaves_requests_and_item_is_back_in_the_feed(client, db_session):
    owner, _, listing, request_id = rented_out(client, db_session)
    complete(client, owner, request_id)

    assert incoming(client, owner) == []
    feed = client.get("/listings", headers=auth(owner)).json()["data"]["items"]
    assert listing in [item["id"] for item in feed]


def test_borrower_sees_the_rental_as_complete(client, db_session):
    owner, borrower, _, request_id = rented_out(client, db_session)
    before = outgoing(client, borrower)[0]
    assert before["rental_status"] == "active"
    assert before["end_time"] is not None

    complete(client, owner, request_id)
    after = outgoing(client, borrower)[0]
    assert after["status"] == "approved"
    assert after["rental_status"] == "complete"
    assert after["end_time"] is None  # no countdown any more


def test_item_can_be_rented_again_after_it_is_returned(client, db_session):
    owner, borrower, listing, request_id = rented_out(client, db_session)
    complete(client, owner, request_id)

    borrower_2, _ = signup_and_login(client, BORROWER_2)
    second = send(client, borrower_2, listing)
    res = approve(client, owner, second)
    assert res.status_code == 200
    assert listing_status(db_session, listing) == "active"
    assert len(rental_rows(db_session)) == 2


def test_only_the_owner_can_close_the_rental(client, db_session):
    _, borrower, listing, request_id = rented_out(client, db_session)
    res = complete(client, borrower, request_id)
    assert res.status_code == 403
    assert listing_status(db_session, listing) == "active"


def test_cannot_close_a_rental_twice_or_a_pending_request(client, db_session):
    owner, _, _, request_id = rented_out(client, db_session)
    assert complete(client, owner, request_id).status_code == 200
    assert complete(client, owner, request_id).status_code == 409

    # A request that was never approved has no rental to close.
    owner_id = rental_rows(db_session)[0][3]
    new_listing = add_listing(db_session, owner_id, title="Lab coat")
    borrower_2, _ = signup_and_login(client, BORROWER_2)
    pending = send(client, borrower_2, new_listing)
    assert complete(client, owner, pending).status_code == 409


def test_close_missing_request_is_404_and_needs_login(client, db_session):
    owner, _, _, request_id = rented_out(client, db_session)
    assert complete(client, owner, 99999).status_code == 404
    assert complete(client, None, request_id).status_code == 401


# ---------------- SCRUM-70: pending requests expire after 3 days with no reply ----------------

from rental_requests import MSG_EXPIRED, REQUEST_EXPIRY_DAYS  # noqa: E402


def make_old(db, request_id, days=REQUEST_EXPIRY_DAYS, extra_hours=1):
    """Pretend the request was sent `days` (+ a bit) ago."""
    sent = datetime.now(timezone.utc).replace(tzinfo=None) - timedelta(days=days, hours=extra_hours)
    db.execute(text("UPDATE rental_requests SET requestedat = :t WHERE requestid = :id"),
               {"t": sent, "id": request_id})
    db.commit()


def test_new_pending_request_says_when_it_expires(client, db_session):
    owner, borrower, listing = setup(client, db_session)
    send(client, borrower, listing)

    mine = outgoing(client, borrower)[0]
    theirs = incoming(client, owner)[0]
    for item in (mine, theirs):
        assert item["status"] == "pending"
        expires = datetime.fromisoformat(item["expires_at"].replace("Z", ""))
        in_3_days = datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=3)
        assert abs((expires - in_3_days).total_seconds()) < 60


def test_old_request_shows_as_expired_to_the_borrower(client, db_session):
    _, borrower, listing = setup(client, db_session)
    request_id = send(client, borrower, listing)
    make_old(db_session, request_id)

    item = outgoing(client, borrower)[0]
    assert item["status"] == "expired"
    assert item["expires_at"] is None


def test_request_just_under_3_days_is_still_pending(client, db_session):
    owner, borrower, listing = setup(client, db_session)
    request_id = send(client, borrower, listing)
    make_old(db_session, request_id, days=2, extra_hours=23)

    assert outgoing(client, borrower)[0]["status"] == "pending"
    assert len(incoming(client, owner)) == 1


def test_owner_no_longer_sees_an_expired_request_or_its_alert(client, db_session):
    owner, borrower, listing = setup(client, db_session)
    request_id = send(client, borrower, listing)
    assert len(client.get("/notifications", headers=auth(owner)).json()) == 1
    make_old(db_session, request_id)

    assert incoming(client, owner) == []
    assert client.get("/notifications", headers=auth(owner)).json() == []


def test_owner_cannot_approve_an_expired_request(client, db_session):
    owner, borrower, listing = setup(client, db_session)
    request_id = send(client, borrower, listing)
    make_old(db_session, request_id)

    res = approve(client, owner, request_id)
    assert res.status_code == 409
    assert res.json()["detail"] == MSG_EXPIRED
    assert listing_status(db_session, listing) == "available"


def test_borrower_can_request_again_after_it_expires(client, db_session):
    owner, borrower, listing = setup(client, db_session)
    old = send(client, borrower, listing)
    make_old(db_session, old)

    status_res = client.get(f"/listings/{listing}/request-status", headers=auth(borrower)).json()
    assert status_res["already_requested"] is False

    new = send(client, borrower, listing)
    assert approve(client, owner, new).status_code == 200
    # The old one stays "expired" for the borrower; it isn't turned into "Rejected".
    statuses = {i["request_id"]: i["status"] for i in outgoing(client, borrower)}
    assert statuses == {old: "expired", new: "approved"}
