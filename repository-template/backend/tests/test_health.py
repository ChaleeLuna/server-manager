import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine

from app import db
from app.main import app

client = TestClient(app)


def test_live_needs_no_database(monkeypatch):
    monkeypatch.setattr(db, "engine", create_engine("sqlite:////no/such/folder/x.db"))
    assert client.get("/api/live").json() == {"status": "ok"}


def test_health_without_a_database(monkeypatch):
    monkeypatch.setattr(db, "engine", None)
    reply = client.get("/api/health")
    assert (reply.status_code, reply.json()) == (200, {"status": "ok", "database": "off"})


def test_health_with_a_working_database(monkeypatch):
    monkeypatch.setattr(db, "engine", create_engine("sqlite://"))
    reply = client.get("/api/health")
    assert (reply.status_code, reply.json()) == (200, {"status": "ok", "database": "ok"})


def test_health_fails_when_the_database_is_down(monkeypatch):
    monkeypatch.setattr(db, "engine", create_engine("sqlite:////no/such/folder/x.db"))
    reply = client.get("/api/health")
    assert (reply.status_code, reply.json()) == (503, {"status": "error", "database": "down"})


@pytest.mark.parametrize("scheme", ["postgres", "postgresql", "postgresql+psycopg"])
def test_database_url_uses_the_installed_driver(scheme):
    url = db.driver_url(f"{scheme}://u:p@host:5432/name")
    assert url == "postgresql+psycopg://u:p@host:5432/name"
