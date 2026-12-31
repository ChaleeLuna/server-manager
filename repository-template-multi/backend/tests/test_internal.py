from fastapi.testclient import TestClient

from app.main import app, internal

client = TestClient(app)


def test_internal_hello():
    reply = client.get("/api/internal/hello")
    assert (reply.status_code, reply.json()) == (200, {"message": "internal"})


def test_internal_routes_have_the_closed_prefix():
    """The frontends' nginx closes /api/internal; another prefix would be open to everyone."""
    assert internal.prefix == "/api/internal"
