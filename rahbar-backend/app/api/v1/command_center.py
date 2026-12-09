from uuid import UUID

from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.dependencies import get_db, require_command_center
from app.application.services.live_viewer_service import LiveViewerService
from app.domain.entities.user import User
from app.schemas.guardian import ActiveSosTripItem, LiveLocationSummaryResponse

router = APIRouter()


@router.get("/active-sos", response_model=list[ActiveSosTripItem])
async def list_active_sos_trips(
    _admin_user: User = Depends(require_command_center),
    db: AsyncSession = Depends(get_db),
):
    return await LiveViewerService(db).list_active_sos_trips()


@router.get("/users/{user_id}/live-summary", response_model=LiveLocationSummaryResponse)
async def get_user_live_summary_command_center(
    user_id: UUID,
    admin_user: User = Depends(require_command_center),
    db: AsyncSession = Depends(get_db),
):
    return await LiveViewerService(db).get_command_center_live_summary(
        admin_user,
        user_id,
    )
