FROM python:3.12-slim

COPY --from=ghcr.io/astral-sh/uv:0.13.16 /uv /uvx /bin/

# The venv lives outside /app so the project bind mount does not hide it.
ENV VIRTUAL_ENV=/opt/venv \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1

# git is required by `dbt debug` and `dbt deps`
RUN apt-get update \
    && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY requirements.txt ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv venv "$VIRTUAL_ENV" \
    && uv pip install -r requirements.txt

# The project is bind-mounted at /app by docker-compose, so code changes need no rebuild.
CMD ["dbt", "--version"]
