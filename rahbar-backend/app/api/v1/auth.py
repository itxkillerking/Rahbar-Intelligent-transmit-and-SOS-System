from fastapi import APIRouter, Body, Depends, HTTPException, Query, Request, status
from datetime import datetime, timezone
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession
from app.schemas.auth import (
    DeviceTokenDeleteRequest,
    DeviceTokenRegisterRequest,
    DeviceTokenResponse,
    OtpRequest,
    OtpRequestResponse,
    OtpVerifyRequest,
    TokenResponse,
    RefreshTokenRequest,
    TokenRefreshResponse,
    LogoutRequest,
    LogoutResponse,
)
from app.api.dependencies import get_current_user, get_db, get_otp_service
from app.application.services.auth_service import AuthService
from app.application.services.otp_service import OTPService
from app.domain.entities.device_token import UserDeviceToken
from app.domain.entities.user import User
from app.core.exceptions import (
    OtpRateLimitError,
    OtpCooldownError,
    OtpDeliveryError,
    RahbarException,
)
from app.core.config import settings
import logging

logger = logging.getLogger(__name__)
router = APIRouter()

@router.post("/request-otp", response_model=OtpRequestResponse, status_code=status.HTTP_200_OK)
async def request_otp(
    payload: OtpRequest,
    otp_service: OTPService = Depends(get_otp_service),
):
    try:
        await otp_service.request_otp(payload.phone_number)
        
        return OtpRequestResponse(
            message="OTP sent successfully",
            expires_in=settings.OTP_EXPIRE_SECONDS,
            resend_after=settings.OTP_RESEND_COOLDOWN_SECONDS,
        )
    except (OtpRateLimitError, OtpCooldownError) as e:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=str(e),
        )
    except OtpDeliveryError as e:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=str(e),
        )
    except RahbarException as e:
        # Fallback for any other business logic exception
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=str(e),
        )
    except Exception as e:
        logger.error(f"Unexpected error in request_otp: {e}", exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="An unexpected error occurred.",
        )

def get_auth_service(db: AsyncSession = Depends(get_db), otp_service: OTPService = Depends(get_otp_service)) -> AuthService:
    return AuthService(db, otp_service)

@router.post("/verify-otp", response_model=TokenResponse)
async def verify_otp(
    payload: OtpVerifyRequest,
    request: Request,
    auth_service: AuthService = Depends(get_auth_service)
):
    try:
        ip = request.client.host if request.client else None
        result = await auth_service.verify_and_login(payload.phone_number, payload.otp, ip_address=ip)
        
        if "error" in result:
            if result["error"] == "invalid_otp":
                raise HTTPException(status_code=400, detail="Invalid or expired OTP")
            elif result["error"] == "inactive_account":
                raise HTTPException(status_code=403, detail="Account is currently unavailable")
                
        return result
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Unexpected error in verify_otp: {e}", exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="An unexpected error occurred.",
        )

@router.post("/refresh", response_model=TokenRefreshResponse)
async def refresh_token(
    payload: RefreshTokenRequest,
    auth_service: AuthService = Depends(get_auth_service)
):
    try:
        result = await auth_service.refresh_token(payload.refresh_token)
        if "error" in result:
            if result["error"] == "service_unavailable":
                raise HTTPException(
                    status_code=503,
                    detail="Authentication service temporarily unavailable",
                )
            raise HTTPException(status_code=401, detail="Invalid or expired session")
        return result
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Unexpected error in refresh_token: {e}", exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="An unexpected error occurred.",
        )

@router.post("/logout", response_model=LogoutResponse)
async def logout(
    payload: LogoutRequest,
    auth_service: AuthService = Depends(get_auth_service)
):
    try:
        result = await auth_service.logout(payload.refresh_token)
        return result
    except Exception as e:
        logger.error(f"Unexpected error in logout: {e}", exc_info=True)
        # Idempotent/safe fallback
        return LogoutResponse(message="Logged out successfully")


@router.post(
    "/device-token",
    response_model=DeviceTokenResponse,
    status_code=status.HTTP_200_OK,
)
async def register_device_token(
    payload: DeviceTokenRegisterRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    clean_token = payload.fcm_token.strip()
    clean_platform = (payload.platform or "android").strip().lower()[:32] or "android"
    clean_label = payload.device_label.strip()[:120] if payload.device_label else None
    now = datetime.now(timezone.utc)

    stmt = select(UserDeviceToken).where(UserDeviceToken.fcm_token == clean_token)
    result = await db.execute(stmt)
    existing = result.scalar_one_or_none()

    if existing is not None:
        existing.user_id = current_user.id
        existing.platform = clean_platform
        if clean_label is not None:
            existing.device_label = clean_label
        existing.updated_at = now
    else:
        db.add(
            UserDeviceToken(
                user_id=current_user.id,
                fcm_token=clean_token,
                platform=clean_platform,
                device_label=clean_label,
                created_at=now,
                updated_at=now,
            )
        )

    await db.commit()
    return DeviceTokenResponse(
        status="ok",
        message="Device token registered successfully",
    )


@router.delete(
    "/device-token",
    response_model=DeviceTokenResponse,
    status_code=status.HTTP_200_OK,
)
async def delete_device_token(
    fcm_token: str | None = Query(default=None, max_length=512),
    payload: DeviceTokenDeleteRequest | None = Body(default=None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    token_value = (fcm_token or (payload.fcm_token if payload else None) or "").strip()
    if token_value:
        stmt = delete(UserDeviceToken).where(
            UserDeviceToken.user_id == current_user.id,
            UserDeviceToken.fcm_token == token_value,
        )
    else:
        stmt = delete(UserDeviceToken).where(
            UserDeviceToken.user_id == current_user.id,
        )
    await db.execute(stmt)
    await db.commit()
    return DeviceTokenResponse(
        status="ok",
        message="Device token removed successfully",
    )

if settings.APP_ENV.strip() in ["development", "staging"] and settings.SMS_PROVIDER.strip() == "dev":
    @router.get("/dev/otp/{phone_number}", include_in_schema=False)
    async def get_dev_otp(phone_number: str):
        """DEVELOPMENT ONLY — NEVER ENABLE IN PRODUCTION."""
        import hashlib
        import hmac
        import secrets

        from app.core.redis import redis_client
        from app.core.security import generate_secure_otp
        from app.schemas.validators import PhoneMixin

        class PhoneNormalizer(PhoneMixin):
            pass

        try:
            normalized_phone = PhoneNormalizer(phone_number=phone_number).phone_number
        except Exception:
            raise HTTPException(status_code=422, detail="Invalid phone format")

        secret_bytes = settings.OTP_HMAC_SECRET.encode()
        phone_hash = hmac.new(
            secret_bytes,
            normalized_phone.encode(),
            hashlib.sha256,
        ).hexdigest()

        dev_key = f"rahbar:dev:otp:{phone_hash}"
        hash_key = f"rahbar:otp:{phone_hash}:hash"
        attempts_key = f"rahbar:otp:{phone_hash}:attempts"

        def _hmac_otp(code: str) -> str:
            return hmac.new(secret_bytes, code.encode(), hashlib.sha256).hexdigest()

        otp = await redis_client.get(dev_key)
        stored_hash = await redis_client.get(hash_key)
        raw_attempts = await redis_client.get(attempts_key)

        try:
            attempts = int(raw_attempts or 0)
        except (TypeError, ValueError):
            attempts = settings.OTP_MAX_ATTEMPTS

        is_live = (
            bool(otp)
            and bool(stored_hash)
            and secrets.compare_digest(str(stored_hash), _hmac_otp(str(otp).strip()))
            and attempts < settings.OTP_MAX_ATTEMPTS
        )

        if not is_live:
            otp = generate_secure_otp(length=6)
            hashed_otp = _hmac_otp(otp)
            pipeline = redis_client.pipeline()
            pipeline.set(hash_key, hashed_otp, ex=settings.OTP_EXPIRE_SECONDS)
            pipeline.set(attempts_key, "0", ex=settings.OTP_EXPIRE_SECONDS)
            pipeline.set(dev_key, otp, ex=settings.OTP_EXPIRE_SECONDS)
            await pipeline.execute()
            ttl = settings.OTP_EXPIRE_SECONDS
        else:
            otp = str(otp).strip()
            ttl = await redis_client.ttl(dev_key)

        return {
            "phone_number": normalized_phone,
            "otp": otp,
            "expires_in": ttl,
            "development_only": True,
        }

