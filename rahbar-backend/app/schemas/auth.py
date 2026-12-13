from pydantic import BaseModel
from app.schemas.validators import PhoneMixin

from pydantic import BaseModel, Field

class OtpRequest(PhoneMixin): pass

class OtpVerifyRequest(PhoneMixin):
    otp: str = Field(pattern=r"^\d{6}$", description="Exactly 6 digits")

class OtpRequestResponse(BaseModel):
    message: str
    expires_in: int
    resend_after: int

class TokenResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    is_new_user: bool = False
    profile_completed: bool = False
    next_step: str = "home"

class RefreshTokenRequest(BaseModel):
    refresh_token: str

class TokenRefreshResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"

class LogoutRequest(BaseModel):
    refresh_token: str

class LogoutResponse(BaseModel):
    message: str


class DeviceTokenRegisterRequest(BaseModel):
    fcm_token: str = Field(min_length=10, max_length=512)
    platform: str = Field(default="android", min_length=2, max_length=32)
    device_label: str | None = Field(default=None, max_length=120)


class DeviceTokenDeleteRequest(BaseModel):
    fcm_token: str | None = Field(default=None, max_length=512)


class DeviceTokenResponse(BaseModel):
    status: str
    message: str
