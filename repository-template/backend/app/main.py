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

# nginx sends only /api/ here, so every route belongs on this router.
api = APIRouter(prefix="/api")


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


app.include_router(api)
