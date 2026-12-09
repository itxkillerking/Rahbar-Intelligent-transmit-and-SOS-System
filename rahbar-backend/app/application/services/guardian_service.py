import re
from datetime import datetime, timezone
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.domain.entities.guardian import EmergencyContact, GuardianLink
from app.domain.entities.profile import UserProfile
from app.domain.entities.user import User
from app.schemas.guardian import (
    EmergencyContactCreate,
    EmergencyContactResponse,
    GuardianLinkResponse,
    GuardianLookupPreview,
    GuardianLookupRequest,
    GuardianNetworkOverview,
)

MAX_GUARDIANS = 5
MAX_EMERGENCY_CONTACTS = 5


def mask_phone_number(phone: str) -> str:
    raw = (phone or "").strip()
    if len(raw) <= 6:
        return f"***{raw[-2:]}" if len(raw) >= 2 else "***"
    return f"{raw[:3]}***{raw[-4:]}"


def resolve_user_display_name(user: User, profile: UserProfile | None) -> str:
    if profile is not None and profile.full_name and profile.full_name.strip():
        return profile.full_name.strip()
    return getattr(user, "rahbar_account_number", None) or "RAHBAR User"


def _normalize_phone_candidates(value: str) -> list[str]:
    cleaned = re.sub(r"[\s\-()]+", "", value.strip())
    candidates: list[str] = []
    if cleaned:
        candidates.append(cleaned)
    digits = re.sub(r"[^0-9]", "", cleaned)
    if digits.startswith("03") and len(digits) == 11:
        candidates.append(f"+92{digits[1:]}")
    elif digits.startswith("923") and len(digits) == 12:
        candidates.append(f"+{digits}")
        candidates.append(f"0{digits[2:]}")
    elif digits.startswith("3") and len(digits) == 10:
        candidates.append(f"+92{digits}")
        candidates.append(f"0{digits}")
    return list(dict.fromkeys(candidates))


def _normalize_account_number(value: str) -> str:
    cleaned = re.sub(r"[\s]+", "", value.strip().upper())
    if not cleaned.startswith("RHB-") and len(cleaned) == 6:
        return f"RHB-{cleaned}"
    return cleaned


def _normalize_cnic(value: str) -> str:
    return re.sub(r"[^0-9]", "", value.strip())


class GuardianService:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def _load_profiles_by_user_id(
        self,
        user_ids: list[UUID],
    ) -> dict[str, UserProfile]:
        if not user_ids:
            return {}
        stmt = select(UserProfile).where(UserProfile.user_id.in_(user_ids))
        result = await self.db.execute(stmt)
        profiles = result.scalars().all()
        return {str(p.user_id): p for p in profiles}

    async def _load_users_by_id(self, user_ids: list[UUID]) -> dict[str, User]:
        if not user_ids:
            return {}
        stmt = select(User).where(User.id.in_(user_ids))
        result = await self.db.execute(stmt)
        users = result.scalars().all()
        return {str(u.id): u for u in users}

    def _to_link_response(
        self,
        link: GuardianLink,
        *,
        counterpart_user_id: UUID,
        users_by_id: dict[str, User],
        profiles_by_uid: dict[str, UserProfile],
    ) -> GuardianLinkResponse:
        uid_key = str(counterpart_user_id)
        counterpart = users_by_id.get(uid_key)
        profile = profiles_by_uid.get(uid_key)
        display_name = (
            resolve_user_display_name(counterpart, profile)
            if counterpart is not None
            else "RAHBAR User"
        )
        account_num = (
            getattr(counterpart, "rahbar_account_number", "") if counterpart else ""
        )
        masked_phone = (
            mask_phone_number(counterpart.phone_number)
            if counterpart is not None
            else "***"
        )
        sms_phone = (
            counterpart.phone_number
            if link.status == "accepted" and counterpart is not None
            else None
        )
        return GuardianLinkResponse(
            id=link.id,
            requester_user_id=link.requester_user_id,
            guardian_user_id=link.guardian_user_id,
            counterpart_user_id=counterpart_user_id,
            counterpart_display_name=display_name,
            counterpart_rahbar_account_number=account_num,
            counterpart_masked_phone=masked_phone,
            sms_phone_number=sms_phone,
            relationship=link.relationship,
            status=link.status,  # type: ignore[arg-type]
            is_primary=link.is_primary,
            created_at=link.created_at,
            responded_at=link.responded_at,
        )

    async def lookup_user(
        self,
        caller: User,
        payload: GuardianLookupRequest,
    ) -> GuardianLookupPreview:
        target_user: User | None = None
        target_profile: UserProfile | None = None

        if payload.query_type == "account_number":
            code = _normalize_account_number(payload.query_value)
            res = await self.db.execute(
                select(User).where(
                    User.rahbar_account_number == code,
                    User.account_status == "active",
                )
            )
            target_user = res.scalar_one_or_none()
        elif payload.query_type == "phone":
            candidates = _normalize_phone_candidates(payload.query_value)
            if candidates:
                res = await self.db.execute(
                    select(User).where(
                        User.phone_number.in_(candidates),
                        User.account_status == "active",
                    )
                )
                target_user = res.scalar_one_or_none()
        elif payload.query_type == "cnic":
            cnic_digits = _normalize_cnic(payload.query_value)
            if len(cnic_digits) != 13:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="CNIC must contain 13 digits",
                )
            prof_res = await self.db.execute(
                select(UserProfile).where(UserProfile.cnic == cnic_digits)
            )
            target_profile = prof_res.scalar_one_or_none()
            if target_profile is not None:
                user_res = await self.db.execute(
                    select(User).where(
                        User.id == target_profile.user_id,
                        User.account_status == "active",
                    )
                )
                target_user = user_res.scalar_one_or_none()

        if target_user is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="No active RAHBAR user found for this lookup",
            )

        if str(target_user.id) == str(caller.id):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="You cannot add yourself as a guardian",
            )

        if target_profile is None:
            prof_res = await self.db.execute(
                select(UserProfile).where(UserProfile.user_id == target_user.id)
            )
            target_profile = prof_res.scalar_one_or_none()

        return GuardianLookupPreview(
            target_user_id=target_user.id,
            display_name=resolve_user_display_name(target_user, target_profile),
            rahbar_account_number=target_user.rahbar_account_number,
            masked_phone=mask_phone_number(target_user.phone_number),
            has_verified_profile=bool(target_user.profile_completed),
        )

    async def send_invite(
        self,
        caller: User,
        guardian_user_id: UUID,
        relationship: str,
        is_primary: bool = False,
    ) -> GuardianLinkResponse:
        if str(guardian_user_id) == str(caller.id):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Cannot invite yourself as a guardian",
            )

        target_res = await self.db.execute(
            select(User).where(
                User.id == guardian_user_id,
                User.account_status == "active",
            )
        )
        target_user = target_res.scalar_one_or_none()
        if target_user is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Guardian user not found",
            )

        existing_links_res = await self.db.execute(
            select(GuardianLink).where(
                GuardianLink.requester_user_id == caller.id,
                GuardianLink.status.in_(["pending", "accepted"]),
            )
        )
        existing_links = list(existing_links_res.scalars().all())
        if any(str(link.guardian_user_id) == str(guardian_user_id) for link in existing_links):
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="A pending or active guardian connection already exists",
            )
        if len(existing_links) >= MAX_GUARDIANS:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Maximum of {MAX_GUARDIANS} guardians allowed",
            )

        if is_primary:
            for prev in existing_links:
                prev.is_primary = False

        new_link = GuardianLink(
            requester_user_id=caller.id,
            guardian_user_id=guardian_user_id,
            relationship=relationship,
            status="pending",
            is_primary=is_primary,
        )
        self.db.add(new_link)
        await self.db.commit()

        profiles = await self._load_profiles_by_user_id([guardian_user_id])
        return self._to_link_response(
            new_link,
            counterpart_user_id=guardian_user_id,
            users_by_id={str(target_user.id): target_user},
            profiles_by_uid=profiles,
        )

    async def respond_to_request(
        self,
        caller: User,
        link_id: UUID,
        action: str,
    ) -> GuardianLinkResponse:
        res = await self.db.execute(
            select(GuardianLink).where(GuardianLink.id == link_id)
        )
        link = res.scalar_one_or_none()
        if link is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Guardian request not found",
            )

        if str(link.guardian_user_id) != str(caller.id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Only the invited guardian can respond to this request",
            )

        if link.status != "pending":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Guardian request has already been processed",
            )

        now = datetime.now(timezone.utc)
        link.status = "accepted" if action == "accept" else "rejected"
        link.responded_at = now
        link.updated_at = now
        await self.db.commit()

        users_by_id = await self._load_users_by_id([link.requester_user_id])
        profiles_by_uid = await self._load_profiles_by_user_id([link.requester_user_id])
        return self._to_link_response(
            link,
            counterpart_user_id=link.requester_user_id,
            users_by_id=users_by_id,
            profiles_by_uid=profiles_by_uid,
        )

    async def revoke_link(self, caller: User, link_id: UUID) -> None:
        res = await self.db.execute(
            select(GuardianLink).where(GuardianLink.id == link_id)
        )
        link = res.scalar_one_or_none()
        if link is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Guardian link not found",
            )

        if str(link.requester_user_id) != str(caller.id) and str(
            link.guardian_user_id
        ) != str(caller.id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Not authorized to modify this guardian link",
            )

        link.status = "revoked"
        link.is_primary = False
        link.updated_at = datetime.now(timezone.utc)
        await self.db.commit()

    async def list_emergency_contacts(
        self,
        caller: User,
    ) -> list[EmergencyContactResponse]:
        res = await self.db.execute(
            select(EmergencyContact).where(
                EmergencyContact.owner_user_id == caller.id
            )
        )
        contacts = res.scalars().all()
        return [EmergencyContactResponse.model_validate(c) for c in contacts]

    async def create_emergency_contact(
        self,
        caller: User,
        payload: EmergencyContactCreate,
    ) -> EmergencyContactResponse:
        existing_res = await self.db.execute(
            select(EmergencyContact).where(
                EmergencyContact.owner_user_id == caller.id
            )
        )
        existing = list(existing_res.scalars().all())
        if len(existing) >= MAX_EMERGENCY_CONTACTS:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Maximum of {MAX_EMERGENCY_CONTACTS} emergency contacts allowed",
            )

        contact = EmergencyContact(
            owner_user_id=caller.id,
            name=payload.name,
            phone_number=payload.phone_number,
            relationship=payload.relationship,
        )
        self.db.add(contact)
        await self.db.commit()
        return EmergencyContactResponse.model_validate(contact)

    async def delete_emergency_contact(
        self,
        caller: User,
        contact_id: UUID,
    ) -> None:
        res = await self.db.execute(
            select(EmergencyContact).where(EmergencyContact.id == contact_id)
        )
        contact = res.scalar_one_or_none()
        if contact is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Emergency contact not found",
            )
        if str(contact.owner_user_id) != str(caller.id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Not authorized to remove this contact",
            )

        await self.db.delete(contact)
        await self.db.commit()

    async def update_live_share(
        self,
        caller: User,
        live_share_enabled: bool,
    ) -> bool:
        caller.live_share_enabled = live_share_enabled
        caller.updated_at = datetime.now(timezone.utc)
        await self.db.commit()
        return bool(caller.live_share_enabled)

    async def get_overview(self, caller: User) -> GuardianNetworkOverview:
        links_res = await self.db.execute(
            select(GuardianLink).where(
                or_(
                    GuardianLink.requester_user_id == caller.id,
                    GuardianLink.guardian_user_id == caller.id,
                ),
                GuardianLink.status.in_(["pending", "accepted"]),
            )
        )
        links = list(links_res.scalars().all())

        counterpart_ids: list[UUID] = []
        for link in links:
            if str(link.requester_user_id) == str(caller.id):
                counterpart_ids.append(link.guardian_user_id)
            else:
                counterpart_ids.append(link.requester_user_id)

        unique_ids = list(dict.fromkeys(counterpart_ids))
        users_by_id = await self._load_users_by_id(unique_ids)
        profiles_by_uid = await self._load_profiles_by_user_id(unique_ids)

        my_guardians: list[GuardianLinkResponse] = []
        incoming_requests: list[GuardianLinkResponse] = []
        watched_wards: list[GuardianLinkResponse] = []

        for link in links:
            if str(link.requester_user_id) == str(caller.id):
                my_guardians.append(
                    self._to_link_response(
                        link,
                        counterpart_user_id=link.guardian_user_id,
                        users_by_id=users_by_id,
                        profiles_by_uid=profiles_by_uid,
                    )
                )
            elif str(link.guardian_user_id) == str(caller.id):
                dto = self._to_link_response(
                    link,
                    counterpart_user_id=link.requester_user_id,
                    users_by_id=users_by_id,
                    profiles_by_uid=profiles_by_uid,
                )
                if link.status == "pending":
                    incoming_requests.append(dto)
                elif link.status == "accepted":
                    watched_wards.append(dto)

        contacts = await self.list_emergency_contacts(caller)
        return GuardianNetworkOverview(
            rahbar_account_number=getattr(caller, "rahbar_account_number", ""),
            live_share_enabled=bool(getattr(caller, "live_share_enabled", True)),
            my_guardians=my_guardians,
            incoming_requests=incoming_requests,
            watched_wards=watched_wards,
            emergency_contacts=contacts,
        )
