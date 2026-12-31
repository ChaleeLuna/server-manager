import os

from fastapi import APIRouter, FastAPI, Response

from app import db

# The API pages are for development; docker-compose.yml turns them on.
docs = os.getenv("API_DOCS") == "1"
app = FastAPI(
    docs_url="/api/docs" if docs else None,
    openapi_url="/api/openapi.json" if docs else None,
    redoc_url=None,
)

# nginx sends only /api/ here, so every route belongs on one of these two routers.
api = APIRouter(prefix="/api")
# Only for private frontends: the nginx of a public one answers 404 for all of /api/internal.
# That is no login: whoever can open a private site can call these.
internal = APIRouter(prefix="/api/internal")


@api.get("/live")
def live() -> dict[str, str]:
    """The process answers. Used by the container's health check."""
    return {"status": "ok"}


@api.get("/health")
def health(response: Response) -> dict[str, str]:
    """The app can do its work. Used by server-manager after every deploy."""
    database = db.database_state()
    if database == "down":
        response.status_code = 503
        return {"status": "error", "database": database}
    return {"status": "ok", "database": database}


@internal.get("/hello")
def internal_hello() -> dict[str, str]:
    """An example; the admin site shows it."""
    return {"message": "internal"}


app.include_router(api)
app.include_router(internal)
