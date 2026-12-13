import pytest
from httpx import AsyncClient, ASGITransport
from unittest.mock import AsyncMock
from app.main import app
from app.api.dependencies import get_otp_service
from app.core.exceptions import OtpDeliveryError, OtpRateLimitError, OtpCooldownError

class MockSuccessOTPService:
    async def request_otp(self, phone: str) -> None:
        pass

class MockRateLimitOTPService:
    async def request_otp(self, phone: str) -> None:
        raise OtpRateLimitError("Too many OTP requests. Please try again later.")

class MockCooldownOTPService:
    async def request_otp(self, phone: str) -> None:
        raise OtpCooldownError("Please wait before requesting another OTP.")

class MockFailureOTPService:
    async def request_otp(self, phone: str) -> None:
        raise OtpDeliveryError("Mock failure")


@pytest.fixture
def mock_success_otp():
    return MockSuccessOTPService()

@pytest.fixture
def mock_failure_otp():
    return MockFailureOTPService()

@pytest.fixture
def mock_rate_limit_otp():
    return MockRateLimitOTPService()

@pytest.fixture
def mock_cooldown_otp():
    return MockCooldownOTPService()


@pytest.mark.asyncio
async def test_request_otp_success(mock_success_otp):
    # Override dependency
    app.dependency_overrides[get_otp_service] = lambda: mock_success_otp
    
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post(
            "/api/v1/auth/request-otp",
            json={"phone_number": "03001234567"}
        )
    
    # Restore dependency
    app.dependency_overrides.clear()
    
    assert response.status_code == 200
    data = response.json()
    assert data["message"] == "OTP sent successfully"
    assert "expires_in" in data
    assert "resend_after" in data
    assert "otp" not in data # Raw OTP must not be leaked

@pytest.mark.asyncio
async def test_request_otp_invalid_phone():
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post(
            "/api/v1/auth/request-otp",
            json={"phone_number": "123"}
        )
        
    assert response.status_code == 422 # Pydantic validation

@pytest.mark.asyncio
async def test_request_otp_sms_failure_503(mock_failure_otp):
    app.dependency_overrides[get_otp_service] = lambda: mock_failure_otp
    
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post(
            "/api/v1/auth/request-otp",
            json={"phone_number": "03009999999"}
        )
        
    app.dependency_overrides.clear()
    
    assert response.status_code == 503
    assert "Mock failure" in response.json()["detail"]

@pytest.mark.asyncio
async def test_request_otp_cooldown_429(mock_cooldown_otp):
    app.dependency_overrides[get_otp_service] = lambda: mock_cooldown_otp
    
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post("/api/v1/auth/request-otp", json={"phone_number": "03008888888"})
        assert response.status_code == 429
        assert "Please wait" in response.json()["detail"]
        
    app.dependency_overrides.clear()

@pytest.mark.asyncio
async def test_request_otp_rate_limit_429(mock_rate_limit_otp):
    app.dependency_overrides[get_otp_service] = lambda: mock_rate_limit_otp
    
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post("/api/v1/auth/request-otp", json={"phone_number": "03001111111"})
        assert response.status_code == 429
        assert "Too many OTP requests" in response.json()["detail"]
        
    app.dependency_overrides.clear()

@pytest.mark.asyncio
async def test_request_otp_no_provider_503():
    # Do NOT mock get_otp_service for this one, so it uses the real provider logic.
    # However, to avoid real Redis failing on the Rate Limit due to closed loop,
    # we must mock the rate_limiter and redis inside the service, or mock redis globally.
    # Actually, we can just mock get_sms_service to return UnconfiguredSmsService, 
    # but that's what it does by default. To prevent Redis errors, we'll patch redis_client.
    with pytest.MonkeyPatch.context() as m:
        from unittest.mock import AsyncMock, MagicMock
        import app.application.services.otp_service as os
        redis_mock = AsyncMock()
        redis_mock.exists.return_value = False
        mock_pipeline = MagicMock()
        redis_mock.pipeline = MagicMock(return_value=mock_pipeline)
        mock_pipeline.execute = AsyncMock()
        m.setattr(os, "redis_client", redis_mock)
        m.setattr(os.RateLimiter, "check", AsyncMock(return_value=True))
        
        from app.api.dependencies import get_sms_service, UnconfiguredSmsService
        app.dependency_overrides[get_sms_service] = lambda: UnconfiguredSmsService()
        
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as ac:
            response = await ac.post(
                "/api/v1/auth/request-otp",
                json={"phone_number": "03007777777"}
            )
            
        app.dependency_overrides.clear()
        
        assert response.status_code == 503
        assert "Failed to send OTP" in response.json()["detail"]

@pytest.mark.asyncio
async def test_verify_otp_invalid_format():
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post("/api/v1/auth/verify-otp", json={"phone_number": "03001234567", "otp": "123"})
        assert response.status_code == 422 # length
        
        response = await ac.post("/api/v1/auth/verify-otp", json={"phone_number": "03001234567", "otp": "12A456"})
        assert response.status_code == 422 # non-numeric

@pytest.mark.asyncio
async def test_verify_otp_invalid_logic():
    # Mock auth_service directly
    from app.application.services.auth_service import AuthService
    from app.api.v1.auth import get_auth_service
    
    class MockAuthService:
        async def verify_and_login(self, phone, otp, ip_address=None):
            return {"error": "invalid_otp"}
            
    app.dependency_overrides[get_auth_service] = lambda: MockAuthService()
    
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post("/api/v1/auth/verify-otp", json={"phone_number": "03001234567", "otp": "123456"})
        
    app.dependency_overrides.clear()
    assert response.status_code == 400
    assert "Invalid or expired OTP" in response.json()["detail"]


@pytest.mark.asyncio
async def test_verify_otp_inactive_account():
    from app.api.v1.auth import get_auth_service
    class MockAuthService:
        async def verify_and_login(self, phone, otp, ip_address=None):
            return {"error": "inactive_account"}
            
    app.dependency_overrides[get_auth_service] = lambda: MockAuthService()
    
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        response = await ac.post("/api/v1/auth/verify-otp", json={"phone_number": "03001234567", "otp": "123456"})
        
    app.dependency_overrides.clear()
    assert response.status_code == 403
    assert "Account is currently unavailable" in response.json()["detail"]


@pytest.mark.asyncio
async def test_dev_otp_route_in_dev_mode():
    from app.core.config import settings
    
    with pytest.MonkeyPatch.context() as m:
        m.setattr(settings, "APP_ENV", "development")
        m.setattr(settings, "SMS_PROVIDER", "dev")
        
        # Need to reload the router to evaluate the `if` block
        import importlib
        import app.api.v1.auth as auth_router_module
        import app.api.v1.router as v1_router_module
        import app.main as main_module
        importlib.reload(auth_router_module)
        importlib.reload(v1_router_module)
        importlib.reload(main_module)
        
        # mock redis
        from unittest.mock import AsyncMock
        import app.core.redis as redis_module
        redis_mock = AsyncMock()
        import hashlib, hmac
        expected_hash = hmac.new(settings.OTP_HMAC_SECRET.encode(), b"123456", hashlib.sha256).hexdigest()
        async def _mock_get(key):
            if ":dev:otp:" in key:
                return "123456"
            if key.endswith(":hash"):
                return expected_hash
            if key.endswith(":attempts"):
                return "0"
            return None
        redis_mock.get.side_effect = _mock_get
        redis_mock.ttl.return_value = 200
        m.setattr(redis_module, "redis_client", redis_mock)
        
        transport = ASGITransport(app=main_module.app)
        async with AsyncClient(transport=transport, base_url="http://test") as ac:
            response = await ac.get("/api/v1/auth/dev/otp/03001234567")
            
        assert response.status_code == 200
        assert response.json()["otp"] == "123456"
        assert response.json()["development_only"] is True


@pytest.mark.asyncio
async def test_dev_otp_route_forbidden_in_prod():
    from app.core.config import settings
    with pytest.MonkeyPatch.context() as m:
        m.setattr(settings, "APP_ENV", "production")
        m.setattr(settings, "SMS_PROVIDER", "twillio")
        
        import importlib
        import app.api.v1.auth as auth_router_module
        import app.api.v1.router as v1_router_module
        import app.main as main_module
        importlib.reload(auth_router_module)
        importlib.reload(v1_router_module)
        importlib.reload(main_module)
        
        transport = ASGITransport(app=main_module.app)
        async with AsyncClient(transport=transport, base_url="http://test") as ac:
            response = await ac.get("/api/v1/auth/dev/otp/03001234567")
            
        assert response.status_code == 404


class _FakePipeline:
    def __init__(self, redis_inst: "_InMemoryRedis"):
        self._redis = redis_inst
        self._ops = []

    def set(self, key: str, value: str, ex: int | None = None):
        self._ops.append(("set", key, str(value), ex))
        return self

    def delete(self, *keys: str):
        self._ops.append(("delete", keys))
        return self

    async def execute(self):
        results = []
        for op in self._ops:
            if op[0] == "set":
                _, key, value, ex = op
                results.append(await self._redis.set(key, value, ex=ex))
            elif op[0] == "delete":
                _, keys = op
                results.append(await self._redis.delete(*keys))
        self._ops.clear()
        return results


class _InMemoryRedis:
    def __init__(self):
        self.store: dict[str, str] = {}
        self.ttls: dict[str, int] = {}

    async def exists(self, key: str) -> int:
        return 1 if key in self.store else 0

    async def get(self, key: str):
        return self.store.get(key)

    async def set(self, key: str, value: str, ex: int | None = None) -> bool:
        self.store[key] = str(value)
        if ex is not None:
            self.ttls[key] = int(ex)
        return True

    async def ttl(self, key: str) -> int:
        if key not in self.store:
            return -2
        return self.ttls.get(key, 300)

    async def incr(self, key: str) -> int:
        val = int(self.store.get(key, "0")) + 1
        self.store[key] = str(val)
        return val

    async def expire(self, key: str, seconds: int) -> bool:
        if key in self.store:
            self.ttls[key] = int(seconds)
            return True
        return False

    async def delete(self, *keys: str) -> int:
        removed = 0
        for key in keys:
            if key in self.store:
                del self.store[key]
                self.ttls.pop(key, None)
                removed += 1
        return removed

    def pipeline(self) -> _FakePipeline:
        return _FakePipeline(self)

    async def eval(self, script: str, numkeys: int, key: str, expected: str) -> int:
        if self.store.get(key) == expected:
            del self.store[key]
            self.ttls.pop(key, None)
            return 1
        return 0


class _ScalarResult:
    def __init__(self, value):
        self._value = value

    def scalar_one_or_none(self):
        return self._value


class _FakeAuthAsyncSession:
    def __init__(self, initial_users=None):
        from app.domain.entities.user import User

        self._user_cls = User
        self.users_by_phone = {}
        for u in initial_users or []:
            self.users_by_phone[u.phone_number] = u
        self.pending = []
        self.sessions = []
        self.committed = False

    def add(self, obj):
        self.pending.append(obj)

    async def flush(self):
        import uuid

        for obj in list(self.pending):
            if getattr(obj, "id", None) is None:
                obj.id = uuid.uuid4()
            if isinstance(obj, self._user_cls):
                if not getattr(obj, "account_status", None):
                    obj.account_status = "active"
                self.users_by_phone[obj.phone_number] = obj
            else:
                self.sessions.append(obj)
        self.pending.clear()

    async def commit(self):
        await self.flush()
        self.committed = True

    async def rollback(self):
        self.pending.clear()

    async def close(self):
        pass

    async def execute(self, stmt):
        compiled = stmt.compile()
        sql_text = str(compiled)
        params = list(compiled.params.values())
        target = params[0] if params else None

        if "rahbar_account_number =" in sql_text:
            for user in self.users_by_phone.values():
                if user.rahbar_account_number == target:
                    return _ScalarResult(user.id)
            return _ScalarResult(None)

        if "phone_number" in sql_text:
            return _ScalarResult(self.users_by_phone.get(target))

        return _ScalarResult(None)


@pytest.mark.asyncio
async def test_e2e_dev_otp_flow_local_03_new_and_existing_user():
    import importlib
    import uuid
    from unittest.mock import patch
    from app.core.config import settings
    from app.api.dependencies import get_db
    from app.domain.entities.user import User

    fake_redis = _InMemoryRedis()
    existing_user = User(
        id=uuid.uuid4(),
        phone_number="+923241234041",
        rahbar_account_number="RHB-EXIST1",
        phone_verified=True,
        profile_completed=True,
        account_status="active",
    )
    fake_db = _FakeAuthAsyncSession(initial_users=[existing_user])

    async def _override_get_db():
        yield fake_db

    with pytest.MonkeyPatch.context() as m:
        m.setattr(settings, "APP_ENV", "development")
        m.setattr(settings, "SMS_PROVIDER", "dev")

        import app.core.redis as redis_mod
        import app.core.rate_limit as rate_limit_mod
        import app.application.services.otp_service as otp_service_mod
        import app.application.services.auth_service as auth_service_mod
        import app.infrastructure.sms.dev as dev_sms_mod
        import app.api.v1.auth as auth_router_mod
        import app.api.v1.router as v1_router_mod
        import app.main as main_mod

        importlib.reload(auth_router_mod)
        importlib.reload(v1_router_mod)
        importlib.reload(main_mod)

        main_mod.app.dependency_overrides[get_db] = _override_get_db
        try:
            with (
                patch.object(redis_mod, "redis_client", fake_redis),
                patch.object(rate_limit_mod, "redis_client", fake_redis),
                patch.object(otp_service_mod, "redis_client", fake_redis),
                patch.object(dev_sms_mod, "redis_client", fake_redis),
                patch.object(otp_service_mod.dispatcher, "dispatch", new=AsyncMock()),
                patch.object(auth_service_mod.dispatcher, "dispatch", new=AsyncMock()),
            ):
                transport = ASGITransport(app=main_mod.app)
                async with AsyncClient(transport=transport, base_url="http://test") as ac:
                    # 1. New user enters local 03XXXXXXXXX format
                    req_new = await ac.post(
                        "/api/v1/auth/request-otp",
                        json={"phone_number": "03241234040"},
                    )
                    assert req_new.status_code == 200

                    # Both local and URL-encoded E.164 dev/otp lookups return the exact OTP
                    dev_local = await ac.get("/api/v1/auth/dev/otp/03241234040")
                    dev_e164 = await ac.get("/api/v1/auth/dev/otp/%2B923241234040")
                    assert dev_local.status_code == 200
                    assert dev_e164.status_code == 200
                    otp_new = dev_local.json()["otp"]
                    assert otp_new == dev_e164.json()["otp"]
                    assert len(otp_new) == 6

                    verify_new = await ac.post(
                        "/api/v1/auth/verify-otp",
                        json={"phone_number": "03241234040", "otp": otp_new},
                    )
                    assert verify_new.status_code == 200
                    new_body = verify_new.json()
                    assert new_body["access_token"]
                    assert new_body["refresh_token"]
                    assert new_body["is_new_user"] is True
                    assert new_body["next_step"] == "complete_profile"

                    # 2. Existing user enters local 03XXXXXXXXX format
                    req_existing = await ac.post(
                        "/api/v1/auth/request-otp",
                        json={"phone_number": "03241234041"},
                    )
                    assert req_existing.status_code == 200

                    dev_existing = await ac.get("/api/v1/auth/dev/otp/%2B923241234041")
                    assert dev_existing.status_code == 200
                    otp_existing = dev_existing.json()["otp"]

                    verify_existing = await ac.post(
                        "/api/v1/auth/verify-otp",
                        json={"phone_number": "03241234041", "otp": otp_existing},
                    )
                    assert verify_existing.status_code == 200
                    existing_body = verify_existing.json()
                    assert existing_body["access_token"]
                    assert existing_body["refresh_token"]
                    assert existing_body["is_new_user"] is False
                    assert existing_body["next_step"] == "home"
        finally:
            main_mod.app.dependency_overrides.clear()

