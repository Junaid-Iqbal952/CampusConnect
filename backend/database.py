import os
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from dotenv import load_dotenv

# This loads the DATABASE_URL from your .env file
load_dotenv()

SQLALCHEMY_DATABASE_URL = os.getenv("DATABASE_URL")

# SPEED: keep a few connections open and reuse them, instead of opening a new
# connection to Supabase on every request (that took ~0.5-1s per click).
#   pool_size / max_overflow : up to 5 always-open connections, 10 at busy moments
#   pool_pre_ping            : checks a connection is alive before using it
#   pool_recycle             : replaces connections older than 5 min (Supabase closes idle ones)
#   prepare_threshold=None   : psycopg 3 + Supabase's transaction pooler (port 6543)
#                              can't use prepared statements, so turn them off
_url = SQLALCHEMY_DATABASE_URL or ""
_pool_options = {}
if _url.startswith("postgresql"):  # Supabase (tests use SQLite, which has its own pool)
    _pool_options = dict(pool_size=5, max_overflow=5, pool_pre_ping=True, pool_recycle=300)
    if _url.startswith("postgresql+psycopg://"):
        _pool_options["connect_args"] = {"prepare_threshold": None}

engine = create_engine(SQLALCHEMY_DATABASE_URL, **_pool_options)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)


def get_db():
    """Give each request its own DB session and always close it afterwards."""
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
