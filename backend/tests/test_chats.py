"""Tests for chat backend (SCRUM-29)."""
from chats import MSG_CLOSED, MSG_EMPTY, MSG_NOT_IN_CHAT, create_chat_for_request
from models import ChatThread
from tests.test_rental_requests import BORROWER, auth, setup, signup_and_login

STRANGER = {**BORROWER, "name": "Omar", "erp": "34567", "email": "omar@khi.iba.edu.pk"}


def make_chat(client, db):
    owner, borrower, listing = setup(client, db)
    res = client.post(f"/listings/{listing}/request", headers=auth(borrower))
    request_id = res.json()["request_id"]
    thread_id = create_chat_for_request(db, request_id)
    db.commit()
    return owner, borrower, request_id, thread_id


def test_header_shows_other_person_and_item(client, db_session):
    owner, _, _, thread = make_chat(client, db_session)
    res = client.get(f"/chats/{thread}", headers=auth(owner))
    assert res.status_code == 200
    assert res.json()["other_user_name"] == "Sara Ahmed"
    assert res.json()["listing_title"] == "Casio calculator"


def test_chat_starts_with_interested_message(client, db_session):
    owner, _, _, thread = make_chat(client, db_session)
    items = client.get(f"/chats/{thread}/messages", headers=auth(owner)).json()["data"]["items"]
    assert [m["text"] for m in items] == ["I'm interested in Casio calculator"]
    assert items[0]["is_mine"] is False


def test_send_then_load_only_new_messages(client, db_session):
    owner, borrower, _, thread = make_chat(client, db_session)
    first = client.get(f"/chats/{thread}/messages", headers=auth(owner)).json()["data"]["items"][0]
    sent = client.post(f"/chats/{thread}/messages", json={"text": "  Sure  "}, headers=auth(owner))
    assert sent.status_code == 201
    url = f"/chats/{thread}/messages?after={first['message_id']}"
    items = client.get(url, headers=auth(borrower)).json()["data"]["items"]
    assert [m["text"] for m in items] == ["Sure"]


def test_empty_message_is_rejected(client, db_session):
    owner, _, _, thread = make_chat(client, db_session)
    res = client.post(f"/chats/{thread}/messages", json={"text": "   "}, headers=auth(owner))
    assert res.status_code == 400
    assert res.json()["detail"] == MSG_EMPTY


def test_stranger_cannot_read_or_send(client, db_session):
    _, _, _, thread = make_chat(client, db_session)
    stranger, _ = signup_and_login(client, STRANGER)
    for res in (
        client.get(f"/chats/{thread}", headers=auth(stranger)),
        client.get(f"/chats/{thread}/messages", headers=auth(stranger)),
        client.post(f"/chats/{thread}/messages", json={"text": "hi"}, headers=auth(stranger)),
    ):
        assert res.status_code == 403
        assert res.json()["detail"] == MSG_NOT_IN_CHAT


def test_closed_chat_cannot_get_new_messages(client, db_session):
    owner, _, _, thread = make_chat(client, db_session)
    db_session.get(ChatThread, thread).isclosed = True
    db_session.commit()
    res = client.post(f"/chats/{thread}/messages", json={"text": "hi"}, headers=auth(owner))
    assert res.status_code == 409
    assert res.json()["detail"] == MSG_CLOSED


def test_calling_twice_reuses_the_same_chat(client, db_session):
    _, _, request_id, thread = make_chat(client, db_session)
    assert create_chat_for_request(db_session, request_id) == thread


def test_login_is_required(client, db_session):
    _, _, _, thread = make_chat(client, db_session)
    assert client.get(f"/chats/{thread}").status_code == 401