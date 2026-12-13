import asyncio
from logging.config import fileConfig

from alembic import context
from sqlalchemy import pool
from sqlalchemy.ext.asyncio import async_engine_from_config

from app.core.config import settings
from app.core.database import Base

# Import models so SQLAlchemy registers them in Base.metadata
from app.domain.entities.user import User
from app.domain.entities.session import DeviceSession
from app.domain.entities.profile import UserProfile
from app.domain.entities.trip import Trip, TrackPoint, TripRoute, TripEvent
from app.domain.entities.guardian import GuardianLink, EmergencyContact, LocationViewAuditLog
from app.domain.entities.device_token import UserDeviceToken


config = context.config

if config.config_file_name is not None:
    fileConfig(config.config_file_name)


# Use the real DATABASE_DIRECT_URL if available, otherwise fallback to DATABASE_URL
# %% is required by ConfigParser if the URL contains encoded % characters.
alembic_url = settings.DATABASE_DIRECT_URL or settings.DATABASE_URL
config.set_main_option(
    "sqlalchemy.url",
    alembic_url.replace("%", "%%"),
)

target_metadata = Base.metadata


# Tables owned by PostgreSQL/PostGIS that Alembic must not manage.
SYSTEM_TABLES = {
    "spatial_ref_sys",
}


def include_object(object, name, type_, reflected, compare_to):
    if type_ == "table" and name in SYSTEM_TABLES:
        return False

    return True


def run_migrations_offline() -> None:
    alembic_url = settings.DATABASE_DIRECT_URL or settings.DATABASE_URL
    context.configure(
        url=alembic_url,
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
        compare_type=True,
        include_object=include_object,
    )

    with context.begin_transaction():
        context.run_migrations()


def do_run_migrations(connection) -> None:
    context.configure(
        connection=connection,
        target_metadata=target_metadata,
        compare_type=True,
        include_object=include_object,
    )

    with context.begin_transaction():
        context.run_migrations()


async def run_async_migrations() -> None:
    connectable = async_engine_from_config(
        config.get_section(config.config_ini_section, {}),
        prefix="sqlalchemy.",
        poolclass=pool.NullPool,
    )

    async with connectable.connect() as connection:
        await connection.run_sync(do_run_migrations)

    await connectable.dispose()


def run_migrations_online() -> None:
    asyncio.run(run_async_migrations())


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()