import logging
from contextlib import asynccontextmanager
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text
from app.api.v1.router import api_router
from app.core.config import settings
from app.core.database import engine
from app.core.logging import logger

@asynccontextmanager
async def lifespan(app: FastAPI):
    logger.info(f"Starting {settings.APP_NAME}")
    if not (settings.DATABASE_URL or "").strip().lower().startswith("sqlite"):
        try:
            async with engine.begin() as conn:
                await conn.execute(
                    text(
                        "ALTER TABLE guardian_links ADD COLUMN IF NOT EXISTS ward_relationship_label VARCHAR(64)"
                    )
                )
                await conn.execute(
                    text(
                        "ALTER TABLE trips ADD COLUMN IF NOT EXISTS sos_status VARCHAR(20) NOT NULL DEFAULT 'none'"
                    )
                )
                await conn.execute(
                    text(
                        "ALTER TABLE trips ADD COLUMN IF NOT EXISTS sos_triggered_at_utc TIMESTAMPTZ"
                    )
                )
                await conn.execute(
                    text(
                        "ALTER TABLE trips ADD COLUMN IF NOT EXISTS sos_resolved_at_utc TIMESTAMPTZ"
                    )
                )
                await conn.execute(
                    text(
                        "ALTER TABLE trips ADD COLUMN IF NOT EXISTS sos_resolution_note VARCHAR(255)"
                    )
                )
                await conn.execute(
                    text(
                        "ALTER TABLE trip_events DROP CONSTRAINT IF EXISTS ck_trip_events_type"
                    )
                )
                await conn.execute(
                    text(
                        "ALTER TABLE trip_events ADD CONSTRAINT ck_trip_events_type CHECK "
                        "(event_type IN ('trip_started', 'destination_changed', 'route_deviation', "
                        "'route_recalculated', 'trip_paused', 'trip_resumed', 'trip_stopped', "
                        "'trip_completed', 'network_lost', 'network_restored', 'gps_lost', "
                        "'gps_restored', 'movement_stopped', 'movement_resumed', 'sos_activated', 'sos_resolved'))"
                    )
                )
        except Exception as exc:
            logger.warning(f"Startup schema guard failed (continuing): {exc}")
    yield
    logger.info(f"Shutting down {settings.APP_NAME}")
app = FastAPI(title=settings.APP_NAME, version="1.0.0", lifespan=lifespan)
origins = ["*"]
app.add_middleware(CORSMiddleware, allow_origins=origins, allow_credentials=True, allow_methods=["*"], allow_headers=["*"])
app.include_router(api_router, prefix=settings.API_V1_PREFIX)
