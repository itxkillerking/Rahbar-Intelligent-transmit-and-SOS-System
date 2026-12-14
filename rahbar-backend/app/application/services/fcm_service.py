import asyncio
import json
import logging
import threading
from datetime import timedelta
from typing import Iterable

from app.core.config import settings

logger = logging.getLogger(__name__)


class FCMService:
    """Dispatches high-priority data-only FCM messages to Guardian devices.

    Degrades gracefully when FIREBASE_SERVICE_ACCOUNT_JSON is unset or invalid
    so local/dev tests and trip ingestion never fail with HTTP 500.
    """

    _init_lock = threading.Lock()
    _initialized = False
    _init_failed = False
    _warned_missing = False

    @classmethod
    def _ensure_initialized(cls):
        if cls._init_failed:
            return None

        raw_json = (settings.FIREBASE_SERVICE_ACCOUNT_JSON or "").strip()
        if not raw_json:
            if not cls._warned_missing:
                logger.warning(
                    "FIREBASE_SERVICE_ACCOUNT_JSON is not configured; skipping FCM push."
                )
                cls._warned_missing = True
            return None

        try:
            import firebase_admin
            from firebase_admin import credentials, messaging
        except Exception as exc:
            logger.warning("firebase_admin unavailable (%s); skipping FCM push.", exc)
            cls._init_failed = True
            return None

        with cls._init_lock:
            if not cls._initialized and not cls._init_failed:
                try:
                    if not firebase_admin._apps:
                        cred_info = json.loads(raw_json)
                        cred = credentials.Certificate(cred_info)
                        firebase_admin.initialize_app(cred)
                    cls._initialized = True
                except Exception as exc:
                    logger.warning(
                        "Failed to initialize Firebase Admin SDK (%s); skipping FCM push.",
                        exc,
                    )
                    cls._init_failed = True
                    return None

        return messaging if cls._initialized else None

    @staticmethod
    def _send_messages_sync(messaging, messages: list) -> int:
        if not messages:
            return 0
        if hasattr(messaging, "send_each"):
            response = messaging.send_each(messages)
            return int(getattr(response, "success_count", 0))
        sent = 0
        for msg in messages:
            try:
                messaging.send(msg)
                sent += 1
            except Exception as exc:
                logger.warning("FCM send failed for single token: %s", exc)
        return sent

    @classmethod
    async def send_sos_alert_to_tokens(
        cls,
        *,
        recipients: Iterable[tuple[str, str]],
        ward_id: str,
        ward_name: str,
        trip_id: str,
        lat: float | None,
        lng: float | None,
        triggered_at: str,
    ) -> int:
        """Send data-only high-priority SOS alerts.

        recipients yields (fcm_token, ward_label) tuples so each guardian gets
        their personalized relationship label.
        """
        messaging = cls._ensure_initialized()
        if messaging is None:
            return 0

        android_cfg = messaging.AndroidConfig(
            priority="high",
            ttl=timedelta(seconds=60),
        )
        messages = []
        seen_tokens: set[str] = set()
        for token, ward_label in recipients:
            clean_token = (token or "").strip()
            if not clean_token or clean_token in seen_tokens:
                continue
            seen_tokens.add(clean_token)
            data = {
                "type": "sos_alert",
                "ward_id": str(ward_id),
                "ward_name": (ward_name or "RAHBAR User").strip(),
                "ward_label": (ward_label or "Protected Member").strip(),
                "trip_id": str(trip_id),
                "lat": "" if lat is None else f"{lat:.6f}",
                "lng": "" if lng is None else f"{lng:.6f}",
                "triggered_at": triggered_at,
            }
            messages.append(
                messaging.Message(
                    token=clean_token,
                    data=data,
                    android=android_cfg,
                )
            )

        if not messages:
            return 0

        try:
            return await asyncio.to_thread(cls._send_messages_sync, messaging, messages)
        except Exception as exc:
            logger.warning("FCM send_sos_alert_to_tokens error: %s", exc)
            return 0

    @classmethod
    async def send_sos_resolved_to_tokens(
        cls,
        *,
        tokens: Iterable[str] | None = None,
        recipients: Iterable[tuple[str, str]] | None = None,
        ward_id: str,
        ward_name: str = "Protected Member",
        trip_id: str,
        resolved_at: str,
    ) -> int:
        messaging = cls._ensure_initialized()
        if messaging is None:
            return 0

        android_cfg = messaging.AndroidConfig(
            priority="high",
            ttl=timedelta(seconds=60),
        )
        seen_tokens: set[str] = set()
        messages = []

        resolved_pairs: list[tuple[str, str]] = []
        if recipients is not None:
            resolved_pairs.extend(recipients)
        if tokens is not None:
            resolved_pairs.extend((tok, "Protected Member") for tok in tokens)

        for token, ward_label in resolved_pairs:
            clean_token = (token or "").strip()
            if not clean_token or clean_token in seen_tokens:
                continue
            seen_tokens.add(clean_token)
            messages.append(
                messaging.Message(
                    token=clean_token,
                    data={
                        "type": "sos_resolved",
                        "ward_id": str(ward_id),
                        "ward_name": (ward_name or "Protected Member").strip(),
                        "ward_label": (ward_label or "Protected Member").strip(),
                        "trip_id": str(trip_id),
                        "resolved_at": resolved_at,
                    },
                    android=android_cfg,
                )
            )

        if not messages:
            return 0

        try:
            return await asyncio.to_thread(cls._send_messages_sync, messaging, messages)
        except Exception as exc:
            logger.warning("FCM send_sos_resolved_to_tokens error: %s", exc)
            return 0
