#!/usr/bin/env bash
#
# start-servers.sh - Start all Mission Control servers (db, backend, frontend)
#
# Usage: ./start-servers.sh [--db-only]
#
# Options:
#   --db-only    Start only the database (for local backend/frontend development)
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Load environment variables if .env exists
if [ -f ".env" ]; then
    set -a
    source .env
    set +a
fi

# Default settings
DB_ONLY=false

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --db-only)
            DB_ONLY=true
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--db-only]"
            echo ""
            echo "Start all Mission Control servers (db, backend, frontend)"
            echo ""
            echo "Options:"
            echo "  --db-only    Start only the database (for local backend/frontend development)"
            echo "  -h, --help   Show this help message"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            echo "Use --help for usage information"
            exit 1
            ;;
    esac
done

echo "Starting Mission Control servers..."

# Kill any previous processes
echo "Checking for previous processes..."
# Kill previous backend processes (uvicorn on port 8000)
lsof -ti:8000 | xargs kill -9 2>/dev/null && echo "  Killed previous backend process" || true
# Kill previous frontend processes (Next.js on port 3000)
lsof -ti:3000 | xargs kill -9 2>/dev/null && echo "  Killed previous frontend process" || true
# Kill previous PostgreSQL processes (on port 5432)
lsof -ti:5432 | xargs kill -9 2>/dev/null && echo "  Killed previous PostgreSQL process" || true

# Start database using Docker
echo "Starting PostgreSQL database..."
docker compose -f compose.yml --env-file .env up -d db redis

# Wait for database to be ready
echo "Waiting for database to be ready..."
MAX_RETRIES=30
RETRY_COUNT=0
while ! docker compose -f compose.yml --env-file .env exec -T db pg_isready -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-mission_control}" >/dev/null 2>&1; do
    RETRY_COUNT=$((RETRY_COUNT + 1))
    if [ $RETRY_COUNT -ge $MAX_RETRIES ]; then
        echo "Database failed to start after $MAX_RETRIES attempts"
        exit 1
    fi
    echo "  Waiting for database... ($RETRY_COUNT/$MAX_RETRIES)"
    sleep 1
done
echo "Database is ready!"

if [ "$DB_ONLY" = true ]; then
    echo ""
    echo "Database started in db-only mode."
    echo "You can now run backend and frontend locally:"
    echo "  Backend:  cd backend && uv run uvicorn app.main:app --reload --port 8000"
    echo "  Frontend: cd frontend && npm run dev"
    exit 0
fi

# Start backend in background
echo "Starting backend server..."
cd "$SCRIPT_DIR/backend"
uv run uvicorn app.main:app --reload --port 8000 &
BACKEND_PID=$!
cd "$SCRIPT_DIR"

# Wait for backend to be ready
echo "Waiting for backend to be ready..."
MAX_RETRIES=30
RETRY_COUNT=0
while ! curl -s http://localhost:8000/health >/dev/null 2>&1; do
    RETRY_COUNT=$((RETRY_COUNT + 1))
    if [ $RETRY_COUNT -ge $MAX_RETRIES ]; then
        echo "Backend failed to start after $MAX_RETRIES attempts"
        echo "Check backend logs for errors."
        kill $BACKEND_PID 2>/dev/null || true
        exit 1
    fi
    echo "  Waiting for backend... ($RETRY_COUNT/$MAX_RETRIES)"
    sleep 1
done
echo "Backend is ready at http://localhost:8000"

# Start frontend in background
echo "Starting frontend server..."
cd "$SCRIPT_DIR/frontend"
npm run dev &
FRONTEND_PID=$!
cd "$SCRIPT_DIR"

echo ""
echo "=========================================="
echo "Mission Control servers started!"
echo "=========================================="
echo "  Database:  localhost:${POSTGRES_PORT:-5432}"
echo "  Backend:   http://localhost:8000"
echo "  Frontend:  http://localhost:3000"
echo ""
echo "Press Ctrl+C to stop all servers"
echo ""

# Wait for any process to exit
wait -n

# Cleanup on exit
echo "Shutting down servers..."
kill $BACKEND_PID 2>/dev/null || true
kill $FRONTEND_PID 2>/dev/null || true
docker compose -f compose.yml --env-file .env down