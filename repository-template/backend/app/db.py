"""Database connection. Without DATABASE_URL the app runs with no database."""

import os
from collections.abc import Iterator

from sqlalchemy import Engine, create_engine, text
from sqlalchemy.engine import make_url
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session


def driver_url(url: str) -> str:
    """server-manager writes postgresql://...; name the driver this app installs."""
    _, rest = url.split("://", 1)
    return f"postgresql+psycopg://{rest}"


def _make_engine() -> Engine | None:
    url = os.getenv("DATABASE_URL")
    if not url:
        return None
    return create_engine(
        make_url(driver_url(url)), pool_pre_ping=True, connect_args={"connect_timeout": 3}
    )


engine = _make_engine()


def database_state() -> str:
    """off (not configured), ok or down"""
    if engine is None:
        return "off"
    try:
        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))
    except SQLAlchemyError:
        return "down"
    return "ok"


def get_session() -> Iterator[Session]:
    """Use in a route: session: Annotated[Session, Depends(get_session)]"""
    if engine is None:
        raise RuntimeError("DATABASE_URL is not set")
    with Session(engine) as session:
        yield session
