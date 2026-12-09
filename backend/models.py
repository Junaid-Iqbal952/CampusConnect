"""
SQLAlchemy models that map to the tables that ALREADY EXIST in Supabase.

We do NOT create tables from Python (no Base.metadata.create_all on the real DB).
The table was made in the Supabase dashboard, so we only describe the columns
we need. Columns we don't list (joineddate, aggregaterating, activedevice...)
are simply left alone and Postgres fills in their defaults / NULL.
"""
from sqlalchemy import Boolean, Column, DateTime, Integer, Numeric, String, false, func
from sqlalchemy.orm import declarative_base

Base = declarative_base()


class User(Base):
    __tablename__ = "users"

    userid = Column(Integer, primary_key=True, autoincrement=True)
    erp = Column(String, unique=True, nullable=False)
    name = Column(String, nullable=False)
    email = Column(String, unique=True, nullable=False)
    passwordhash = Column(String, nullable=False)
    activedeviceid = Column(String, nullable=True)
   ##lastseen = Column(DateTime(timezone=True), nullable=True)


class Listing(Base):
    __tablename__ = "listings"

    listingid = Column(Integer, primary_key=True, autoincrement=True)
    userid = Column(Integer, nullable=False)
    title = Column(String, nullable=False)
    description = Column(String, nullable=False)
    photourl = Column(String, nullable=False)
    hourlyrate = Column(Numeric(10, 2), nullable=False)
    condition = Column(String, nullable=False)
    maxduration = Column(Integer, nullable=False)
    negotiable = Column(Boolean, nullable=False)
    campus = Column(String, nullable=False)
    # We never set these two: the database fills them in (status = 'available').
    status = Column(String, server_default="available")
    postedat = Column(DateTime, server_default=func.now())


# ---------- Rental requests (SCRUM-37) ----------
# The table already exists in Supabase (Sprint 0 schema).
# "status" is a Postgres ENUM there (requeststatus). The code
# writes enum values as plain SQL text, e.g. status = 'pending', which Postgres
# accepts for enums. This model is mainly so the tests can create the table
# in SQLite.

class RentalRequest(Base):
    __tablename__ = "rental_requests"

    requestid = Column(Integer, primary_key=True, autoincrement=True)
    listingid = Column(Integer, nullable=False)
    borrowerid = Column(Integer, nullable=False)
    status = Column(String, nullable=False)
    requestedat = Column(DateTime, server_default=func.now())


# ---------- Rentals (delete listing SCRUM-25, mark Active SCRUM-49) ----------
# The table already exists in Supabase. A rental is created when the owner
# approves a request (rental_requests.py). status is the rentalstatus enum:
# active / overdue / complete. Times are UTC.

class Rental(Base):
    __tablename__ = "rentals"

    rentalid = Column(Integer, primary_key=True, autoincrement=True)
    listingid = Column(Integer, nullable=False)
    requestid = Column(Integer)
    borrowerid = Column(Integer)
    lenderid = Column(Integer)
    starttime = Column(DateTime)
    endtime = Column(DateTime)
    status = Column(String)


# Chat (SCRUM-29)

class ChatThread(Base):
    __tablename__ = "chat_threads"

    threadid = Column(Integer, primary_key=True, autoincrement=True)
    listingid = Column(Integer, nullable=True)
    borrowerid = Column(Integer, nullable=True)   # new after database change
    isclosed = Column(Boolean, server_default=false())
    createdat = Column(DateTime, server_default=func.now())


class ThreadParticipant(Base):
    __tablename__ = "thread_participants"

    threadid = Column(Integer, primary_key=True)
    userid = Column(Integer, primary_key=True)
    typingat = Column(DateTime, nullable=True)  # when the user last typed


class Message(Base):
    __tablename__ = "messages"

    messageid = Column(Integer, primary_key=True, autoincrement=True)
    threadid = Column(Integer)
    senderid = Column(Integer)
    text = Column(String)
    imageurl = Column(String, nullable=True)
    sentat = Column(DateTime, server_default=func.now())
    isread = Column(Boolean, server_default=false())


class Notification(Base):
    __tablename__ = "notifications"

    notificationid = Column(Integer, primary_key=True, autoincrement=True)
    userid = Column(Integer, nullable=False)      # the owner who gets the alert
    requestid = Column(Integer, nullable=False)   # the request that caused it
    createdat = Column(DateTime, server_default=func.now())