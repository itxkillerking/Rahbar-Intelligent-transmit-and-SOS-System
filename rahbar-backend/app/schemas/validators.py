import re
from typing import Annotated
from pydantic import StringConstraints, field_validator, BaseModel, EmailStr

def normalize_pakistani_phone(value: str) -> str:
    raw = (value or "").strip()
    cleaned = re.sub(r"[\s\-().]+", "", raw)
    if cleaned.startswith("00") and len(cleaned) > 4:
        cleaned = "+" + cleaned[2:]
    if cleaned.startswith("03") and len(cleaned) == 11 and cleaned.isdigit():
        cleaned = "+92" + cleaned[1:]
    elif cleaned.startswith("923") and len(cleaned) == 12 and cleaned.isdigit():
        cleaned = "+" + cleaned
    elif cleaned.startswith("3") and len(cleaned) == 10 and cleaned.isdigit():
        cleaned = "+92" + cleaned
    return cleaned


class PhoneMixin(BaseModel):
    phone_number: str

    @field_validator("phone_number")
    @classmethod
    def validate_phone(cls, v: str) -> str:
        v = normalize_pakistani_phone(v)
        # Check basic E.164 format
        if not re.match(r'^\+[1-9]\d{1,14}$', v):
            raise ValueError("Phone number must be in valid E.164 format (e.g. +923001234567)")
        # If it's a Pakistan number, enforce exact length (13 chars: +92 plus 10 digits)
        if v.startswith("+92") and len(v) != 13:
            raise ValueError("Invalid Pakistan phone number length")
        return v

class UsernameMixin(BaseModel):
    username: Annotated[str, StringConstraints(strip_whitespace=True, min_length=3, max_length=30)]

    @field_validator("username")
    @classmethod
    def validate_username(cls, v: str) -> str:
        if not re.match(r'^[a-zA-Z0-9_]+$', v):
            raise ValueError("Username can only contain alphanumeric characters and underscores")
        return v.lower()

class FullNameMixin(BaseModel):
    full_name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=100)]

    @field_validator("full_name")
    @classmethod
    def validate_full_name(cls, v: str) -> str:
        if not re.match(r'^[a-zA-Z\s\-]+$', v):
            raise ValueError("Full name contains invalid characters")
        return v.title()

class EmailMixin(BaseModel):
    # Only validates the format of the email, not ownership
    email: EmailStr
