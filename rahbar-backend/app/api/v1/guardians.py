from uuid import UUID

from fastapi import APIRouter, Depends, Response, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.dependencies import get_current_user, get_db
from app.application.services.guardian_service import GuardianService
from app.application.services.live_viewer_service import LiveViewerService
from app.domain.entities.user import User
from app.schemas.guardian import (
    EmergencyContactCreate,
    EmergencyContactResponse,
    GuardianInviteCreate,
    GuardianLinkLabelUpdate,
    GuardianLinkResponse,
    GuardianLookupPreview,
    GuardianLookupRequest,
    GuardianNetworkOverview,
    GuardianRespondRequest,
    LiveLocationSummaryResponse,
    LiveShareSettingResponse,
    LiveShareSettingUpdate,
)

router = APIRouter()


@router.get("/overview", response_model=GuardianNetworkOverview)
async def get_guardian_overview(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).get_overview(current_user)


@router.post("/lookup", response_model=GuardianLookupPreview)
async def lookup_guardian_candidate(
    payload: GuardianLookupRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).lookup_user(current_user, payload)


@router.post(
    "/requests",
    response_model=GuardianLinkResponse,
    status_code=status.HTTP_201_CREATED,
)
@router.post(
    "/invite",
    response_model=GuardianLinkResponse,
    status_code=status.HTTP_201_CREATED,
)
async def send_guardian_request(
    payload: GuardianInviteCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).send_invite(
        caller=current_user,
        guardian_user_id=payload.guardian_user_id,
        query_type=payload.query_type,
        query_value=payload.query_value,
        relationship=payload.relationship,
        is_primary=payload.is_primary,
    )


@router.post("/requests/{link_id}/respond", response_model=GuardianLinkResponse)
async def respond_to_guardian_request(
    link_id: UUID,
    payload: GuardianRespondRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).respond_to_request(
        caller=current_user,
        link_id=link_id,
        action=payload.action,
        ward_relationship_label=payload.ward_relationship_label,
    )


@router.patch("/links/{link_id}", response_model=GuardianLinkResponse)
@router.patch("/links/{link_id}/label", response_model=GuardianLinkResponse)
async def update_guardian_link_label(
    link_id: UUID,
    payload: GuardianLinkLabelUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).update_ward_relationship_label(
        caller=current_user,
        link_id=link_id,
        ward_relationship_label=payload.ward_relationship_label,
    )


@router.delete("/links/{link_id}", status_code=status.HTTP_204_NO_CONTENT)
async def revoke_guardian_link(
    link_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    await GuardianService(db).revoke_link(current_user, link_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.get("/contacts", response_model=list[EmergencyContactResponse])
@router.get("/emergency-contacts", response_model=list[EmergencyContactResponse])
async def list_emergency_contacts(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).list_emergency_contacts(current_user)


@router.post(
    "/contacts",
    response_model=EmergencyContactResponse,
    status_code=status.HTTP_201_CREATED,
)
@router.post(
    "/emergency-contacts",
    response_model=EmergencyContactResponse,
    status_code=status.HTTP_201_CREATED,
)
async def create_emergency_contact(
    payload: EmergencyContactCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await GuardianService(db).create_emergency_contact(current_user, payload)


@router.delete("/contacts/{contact_id}", status_code=status.HTTP_204_NO_CONTENT)
@router.delete("/emergency-contacts/{contact_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_emergency_contact(
    contact_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    await GuardianService(db).delete_emergency_contact(current_user, contact_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.patch("/live-share", response_model=LiveShareSettingResponse)
async def update_live_share_setting(
    payload: LiveShareSettingUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    enabled = await GuardianService(db).update_live_share(
        current_user,
        payload.live_share_enabled,
    )
    return LiveShareSettingResponse(live_share_enabled=enabled)


@router.get("/wards/{ward_id}/live-summary", response_model=LiveLocationSummaryResponse)
async def get_ward_live_summary(
    ward_id: UUID,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await LiveViewerService(db).get_ward_live_summary(current_user, ward_id)
