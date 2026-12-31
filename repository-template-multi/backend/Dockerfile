FROM ghcr.io/astral-sh/uv:0.14.0 AS uv

FROM python:3.14.11-slim AS base
WORKDIR /app
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT=/venv UV_PYTHON_DOWNLOADS=never
COPY --from=uv /uv /usr/local/bin/uv
COPY pyproject.toml uv.lock ./

FROM base AS deps
RUN uv sync --frozen --no-dev --no-cache

# development and tests: docker-compose.yml mounts the code over this
FROM base AS dev
RUN uv sync --frozen --no-cache
ENV PATH=/venv/bin:$PATH
COPY . .
CMD ["sh", "start.sh", "--reload"]

FROM dev AS test
RUN pytest -q

FROM python:3.14.11-slim AS runtime
WORKDIR /app
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PATH=/venv/bin:$PATH
RUN useradd --system --uid 10001 app
COPY --from=deps /venv /venv
COPY . .
USER app
CMD ["sh", "start.sh"]
