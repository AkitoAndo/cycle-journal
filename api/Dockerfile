FROM python:3.12-slim

WORKDIR /app

# Install uv for fast dependency management
COPY --from=ghcr.io/astral-sh/uv:latest /uv /usr/local/bin/uv

# Copy dependency files
COPY pyproject.toml uv.lock* ./

# Install dependencies
RUN uv sync --frozen --no-dev --no-install-project

# Cache Janome's large Python dictionary modules in the image. Compiling them
# on the first coach request can exhaust a Cloud Run instance's memory.
RUN .venv/bin/python -c "from janome.tokenizer import Tokenizer; Tokenizer()"

# Copy application
COPY app/ app/

EXPOSE 8080

CMD ["uv", "run", "uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080"]
