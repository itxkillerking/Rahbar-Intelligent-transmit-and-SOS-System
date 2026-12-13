from sqlalchemy.ext.asyncio import create_async_engine, async_sessionmaker, AsyncSession
from sqlalchemy.orm import declarative_base
from app.core.config import settings

_db_url = (settings.DATABASE_URL or "").strip()
_engine_kwargs: dict = {
    "echo": settings.APP_DEBUG,
    "hide_parameters": True,
    "pool_pre_ping": True,
}
if not _db_url.lower().startswith("sqlite"):
    _engine_kwargs.update(
        {
            "pool_recycle": 240,
            "pool_timeout": 30,
            "pool_size": 5,
            "max_overflow": 10,
        }
    )

engine = create_async_engine(_db_url, **_engine_kwargs)
AsyncSessionLocal = async_sessionmaker(bind=engine, class_=AsyncSession, expire_on_commit=False)
Base = declarative_base()
