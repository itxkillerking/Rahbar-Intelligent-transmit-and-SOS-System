import logging
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.dependencies import get_current_user, get_db
from app.application.services.trip_sync_service import (
    TripNotFoundError,
    TripOwnershipError,
    TripSyncService,
)
from app.domain.entities.user import User
from app.schemas.trip import (
    BatchAckResponse,
    TrackPointBatchRequest,
    TripDetailResponse,
    TripEventBatchRequest,
    TripPatchRequest,
    TripRouteBatchRequest,
    TripSummaryResponse,
    TripUpsertRequest,
)

logger = logging.getLogger(__name__)
router = APIRouter()


def get_trip_sync_service(db: AsyncSession = Depends(get_db)) -> TripSyncService:
    return TripSyncService(db)


@router.post("", response_model=BatchAckResponse)
async def upsert_trip(
    payload: TripUpsertRequest,
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    try:
        return await service.upsert_trip(user, payload)
    except TripOwnershipError as exc:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=str(exc),
        )
    except Exception as exc:
        logger.error("Error upserting trip: %s", exc, exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to persist trip state.",
        )


@router.patch("/{trip_id}", response_model=BatchAckResponse)
async def patch_trip(
    trip_id: UUID,
    payload: TripPatchRequest,
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    try:
        return await service.patch_trip(user, trip_id, payload)
    except TripNotFoundError as exc:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    except TripOwnershipError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    except Exception as exc:
        logger.error("Error updating trip: %s", exc, exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to update trip state.",
        )


@router.post("/{trip_id}/points/batch", response_model=BatchAckResponse)
async def upload_track_points_batch(
    trip_id: UUID,
    payload: TrackPointBatchRequest,
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    try:
        return await service.ingest_points_batch(user, trip_id, payload)
    except TripNotFoundError as exc:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    except TripOwnershipError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    except Exception as exc:
        logger.error("Error ingesting track point batch: %s", exc, exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to persist track points.",
        )


@router.post("/{trip_id}/events/batch", response_model=BatchAckResponse)
async def upload_trip_events_batch(
    trip_id: UUID,
    payload: TripEventBatchRequest,
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    try:
        return await service.ingest_events_batch(user, trip_id, payload)
    except TripNotFoundError as exc:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    except TripOwnershipError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    except Exception as exc:
        logger.error("Error ingesting trip events batch: %s", exc, exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to persist trip events.",
        )


@router.post("/{trip_id}/routes/batch", response_model=BatchAckResponse)
async def upload_trip_routes_batch(
    trip_id: UUID,
    payload: TripRouteBatchRequest,
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    try:
        return await service.ingest_routes_batch(user, trip_id, payload)
    except TripNotFoundError as exc:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    except TripOwnershipError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    except Exception as exc:
        logger.error("Error ingesting trip routes batch: %s", exc, exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to persist trip routes.",
        )


@router.get("", response_model=list[TripSummaryResponse])
async def list_my_trips(
    limit: int = Query(default=25, ge=1, le=100),
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    return await service.list_trips(user, limit=limit)


@router.get("/{trip_id}", response_model=TripDetailResponse)
async def get_my_trip_detail(
    trip_id: UUID,
    user: User = Depends(get_current_user),
    service: TripSyncService = Depends(get_trip_sync_service),
):
    try:
        return await service.get_trip_detail(user, trip_id)
    except TripNotFoundError as exc:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    except TripOwnershipError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
