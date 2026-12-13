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
        except Exception as exc:
            logger.warning(f"Startup schema guard failed (continuing): {exc}")
    yield
    logger.info(f"Shutting down {settings.APP_NAME}")
app = FastAPI(title=settings.APP_NAME, version="1.0.0", lifespan=lifespan)
origins = ["*"]
app.add_middleware(CORSMiddleware, allow_origins=origins, allow_credentials=True, allow_methods=["*"], allow_headers=["*"])
app.include_router(api_router, prefix=settings.API_V1_PREFIX)
