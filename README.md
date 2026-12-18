# CampusConnect

CampusConnect is a peer-to-peer rental marketplace for IBA students. Students lend and rent everyday academic and tech essentials (financial calculators, chargers, stationery) for a small hourly fee, instead of asking around in unstructured WhatsApp groups. Only students with an `@khi.iba.edu.pk` email can sign up.

Software Engineering group project: Aliza Samreen Agha, Syeda Fatima Batool, Junaid Iqbal, Ayesha Mansoor.

---

## Main features

**Accounts and security**
- Sign up with an IBA email, verified with a 6-digit code sent by email
- Log in with ERP or email; forgot password and change password, both with an email code
- Passwords are hashed with bcrypt; logins use JWT tokens
- One-device login: logging in on a new device logs out the old one

**Listings**
- Post an item with a photo, hourly rate, condition, campus (Main/City) and maximum rental duration
- Browse the listings feed with search, filters and sorting; open an item's detail page and the owner's profile
- Edit or delete your own listings from My Dashboard

**Renting**
- Request to rent an item; the owner sees all requests in **Requests** on their dashboard
- The owner approves one request and picks an end date. In one step: the other requests are declined, a rental is created, the item leaves the feed, and a chat opens between owner and borrower
- Borrowers track their requests in **My Requests** (Pending / Accepted / Rejected / Expired / Returned)
- Live countdown to the end of each rental, for both sides
- **Overdue** shown in red to the borrower after the end time
- The owner can mark an item **Returned early** or **Item collected**; the rental is completed and the item becomes available again
- Requests with no reply expire automatically after 3 days

**Chat**
- A private chat between owner and borrower, opened when a request is approved
- Unread counts, online status, typing dots, photo messages, auto-scroll
- The chat closes for both people when the rental is complete

**Also**
- Notifications bell for new requests
- Ratings after a rental (anonymous or with your name, now or later), shown on profiles
- History of everything you rented and borrowed
- Campus map and side menu

---

## Tech stack

| Part | Technology |
|---|---|
| Frontend | Flutter (web), Dart |
| Backend | Python, FastAPI, Uvicorn, SQLAlchemy |
| Database | PostgreSQL hosted on Supabase |
| Photos | Cloudinary |
| Email codes | Gmail SMTP (App Password) |
| Tests | pytest (backend), flutter_test (frontend) |

---

## Project structure

```
CampusConnect/
├── README.md                 this file
├── backend/                  FastAPI server
│   ├── main.py               starts the app, health check, email codes
│   ├── database.py           connection to Supabase (connection pool)
│   ├── models.py             database tables as Python classes
│   ├── security.py           bcrypt passwords, JWT settings
│   ├── session.py            login token check + one-device rule
│   ├── auth.py               sign up, log in, log out, passwords
│   ├── listings.py           feed, post, edit, delete
│   ├── rental_requests.py    request, approve, close rental, expiry
│   ├── chats.py              chat threads, messages, photos, typing
│   ├── notifications.py, profile.py, ratings.py, cloudinary_utils.py
│   ├── requirements.txt      Python packages
│   ├── .env.example          template for the secret settings
│   └── tests/                backend tests (no real database needed)
└── frontend/                 Flutter app
    ├── lib/                  one file per screen + one *_api.dart per feature
    ├── test/                 widget tests (no backend needed)
    └── pubspec.yaml          Flutter packages
```

---

## How to build and run

You run two things: the **backend** (FastAPI, port 8000) and the **frontend** (Flutter web in Chrome).

### 1. Requirements

- **Python 3.11 or newer**: check with `python --version`
- **Flutter SDK** (stable channel, Dart 3.x): check with `flutter --version` and `flutter doctor`
- **Google Chrome**, to run the web app
- **Git**

### 2. Get the code

```bash
git clone https://github.com/Junaid-Iqbal952/CampusConnect.git
cd CampusConnect
```

### 3. Set up the backend

From the project root:

```bash
python -m venv venv
venv\Scripts\activate              # Windows (PowerShell)
# source venv/bin/activate         # Mac / Linux

cd backend
pip install -r requirements.txt
copy .env.example .env             # Mac / Linux: cp .env.example .env
```

If PowerShell says *"running scripts is disabled on this system"*, run this once and try again:
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

Then open `backend/.env` and fill in the real values. These are secrets: ask the team for them, and **never commit `.env`** (it is in `.gitignore`).

| Setting | What it is |
|---|---|
| `DATABASE_URL` | Supabase connection string (Project Settings → Database → Connection string → **Transaction pooler**) |
| `JWT_SECRET` | Long random string used to sign login tokens; the whole team must use the same one |
| `CLOUDINARY_URL` | Cloudinary account URL, for photo uploads |
| `SMTP_USER`, `SMTP_PASS` | Project Gmail address and its **App Password**, for email codes |
| `SMTP_ENABLED` | `true` to send real emails. Set to `false` while testing: the 6-digit codes are then printed in the backend terminal instead |

The database tables already exist in the team's Supabase project, so there is no migration step.

### 4. Run the backend

From the `backend` folder, with the virtual environment active:

```bash
uvicorn main:app --reload
```

Check it in the browser:
- http://127.0.0.1:8000 should say *"CampusConnect backend is running and database is connected"*
- http://127.0.0.1:8000/docs shows every API endpoint and lets you try them

Leave this terminal running.

### 5. Run the frontend

Open a **second** terminal:

```bash
cd frontend
flutter pub get
flutter run -d chrome
```

The app opens in Chrome and talks to the backend at `http://127.0.0.1:8000`.

- For a faster app (e.g. for a demo), use release mode: `flutter run -d chrome --release`
- If the backend runs somewhere else, pass its address:
  `flutter run -d chrome --dart-define=API_URL=http://<host>:8000`
  (Android emulator: `--dart-define=API_URL=http://10.0.2.2:8000`)

### 6. Build the web app (optional)

```bash
cd frontend
flutter build web --release
```

The finished site is in `frontend/build/web/` and can be served by any static web server.

---

## Running the tests

**Backend**, from `backend` with the virtual environment active:

```bash
pytest -q
```

The tests use a temporary in-memory SQLite database, so they don't need Supabase, Cloudinary or email, and never touch real data.

**Frontend**, from `frontend`:

```bash
flutter test
```

The widget tests use fake APIs, so the backend does not need to be running.

---

## Trying it out

1. Sign up with an `@khi.iba.edu.pk` email and enter the 6-digit code (from your inbox, or from the backend terminal if `SMTP_ENABLED=false`).
2. Post a listing with a photo from the side menu.
3. In a second browser (e.g. Edge, or a Chrome incognito window), sign up as another student and request the item.
4. Back as the owner, open **My Dashboard → Requests**, approve the request and pick an end date.
5. Both users can now chat; the borrower sees the countdown in **My Requests**.
6. When the item is back, the owner clicks **Returned early** or **Item collected**.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `ModuleNotFoundError` when starting the backend | Activate the virtual environment, then `pip install -r requirements.txt` again |
| Home page shows *"Error connecting to database"* | Check `DATABASE_URL` in `backend/.env` (use the Transaction pooler URL and the right password) |
| `SMTP_USER and SMTP_PASS must be set` | Fill them in `.env`, or set `SMTP_ENABLED=false` to print codes in the terminal |
| Photo upload fails | Check `CLOUDINARY_URL` in `.env` |
| App shows network errors | Make sure the backend terminal is still running on port 8000 |
| "You were logged in on another device" | Expected: one-device login. Log in again on this device |

More backend details (every endpoint, request and response) are in [`backend/README.md`](backend/README.md) and at http://127.0.0.1:8000/docs while the server runs.
