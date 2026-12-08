# CampusConnect backend (FastAPI)

## First-time setup (Windows, from the `backend` folder)

```bash
python -m venv venv
venv\Scripts\activate            # Mac/Linux: source venv/bin/activate
pip install -r requirements.txt
copy .env.example .env           # Mac/Linux: cp .env.example .env
```

If PowerShell says *"running scripts is disabled on this system"* when activating, run this once and try again:
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

Open `.env` and paste the real `DATABASE_URL` (Supabase → Connect → Transaction pooler)
and the team's shared `JWT_SECRET`.

## Run the server

```bash
venv\Scripts\activate
uvicorn main:app --reload
```

- http://127.0.0.1:8000 → should say "database is connected"
- http://127.0.0.1:8000/docs → try `/auth/signup` and `/auth/login` in the browser

## Run the tests

```bash
pytest -v
```

Tests use a temporary in-memory database, so they don't need Supabase and never touch real data.

## Auth endpoints

| Method | Path | Body | Success | Errors (`{"detail": "..."}`) |
|---|---|---|---|---|
| POST | `/auth/signup` | `name, erp, email, password` | 201 `{token, user}` | 400 invalid field, 409 ERP/email already used |
| POST | `/auth/login` | `identifier` (ERP or email), `password` | 200 `{token, user}` | 401 `Wrong username or password` |
| POST | `/auth/change-password` | `erp, current_password, new_password` + header `Authorization: Bearer <token>` | 200 `{message}` | 400 wrong ERP/current password, too short, or same as current; 401 not logged in / logged in on another device |
| POST | `/listings` | form: `title, description, hourly_rate, condition, max_duration (days), negotiable, campus (Main/City), photo (jpg/png)` + header `Authorization: Bearer <token>` | 201 `{message, data}` | 400 invalid field or photo, 401 not logged in, 502 photo upload failed |
| GET | `/listings/mine` | header `Authorization: Bearer <token>` | 200 `{data: {items}}` (your own listings, newest first, each with `status`) | 401 not logged in |
| PUT | `/listings/{id}` | same form as POST, but `photo` is optional (leave it out to keep the old photo) + header `Authorization: Bearer <token>` | 200 `{message, data}` | 400 invalid field or photo, 401 not logged in, 403 not your listing, 404 no such listing, 409 listing not available, 502 photo upload failed |
## Rental requests (SCRUM-37, 38, 39, 49, 53) — `rental_requests.py`

All need `Authorization: Bearer <token>`.

| Method | Path | Success | Errors (`{"detail": "..."}`) |
|---|---|---|---|
| POST | `/listings/{id}/request` | 201 `{request_id, status: "pending", message}` | 400 own listing, 404 no such listing, 409 already requested / not available |
| GET | `/listings/{id}/request-status` | 200 `{is_owner, already_requested, listing_available}` | 404 |
| GET | `/requests/outgoing` (SCRUM-53) | 200 list of MY requests, newest first: `{request_id, listing_id, listing_name, listing_photo, owner_name, status (pending/approved/declined), requested_at, end_time, thread_id}` (`end_time` and `thread_id` only when approved) | 401 |
| GET | `/requests/incoming` (SCRUM-38) | 200 list of the owner's requests, grouped by listing, newest first in each: pending ones for available items, plus the approved one of each item rented out now. Fields: `{request_id, listing_id, listing_name, listing_photo, max_duration, borrower_name, borrower_erp, status, requested_at, end_time, thread_id}` (`end_time` and `thread_id` only for approved) | 401 |
| POST | `/requests/{request_id}/approve` (SCRUM-39 + 49, owner only). Body: `{"end_time": "2026-12-03T12:00:00Z"}` | 200 `{request_id, status: "approved", declined_count, rental_id, start_time, end_time, message}`. Other pending requests for the item become `declined`, a `rentals` row starts now (status `active`), and the listing becomes `active` (leaves the feed) | 400 end time in the past / beyond the listing's max duration (days), 403 not your listing, 404 no such request, 409 not pending / item not available / already approved one, 422 no end_time |

Enum words (`pending`, `approved`, `declined`, listing `available`/`active`, rental `active`) are constants at the top of `rental_requests.py`. Rental times are stored in UTC.
