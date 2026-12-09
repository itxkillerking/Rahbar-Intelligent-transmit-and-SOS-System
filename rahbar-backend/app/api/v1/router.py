from fastapi import APIRouter
from app.api.v1 import auth, command_center, guardians, health, profile, trips
api_router = APIRouter()
api_router.include_router(health.router, tags=["Health"])
api_router.include_router(auth.router, prefix="/auth", tags=["Authentication"])
api_router.include_router(profile.router, prefix="/profile", tags=["Profile"])
api_router.include_router(trips.router, prefix="/trips", tags=["Trips"])
api_router.include_router(guardians.router, prefix="/guardians", tags=["Guardians"])
api_router.include_router(
    command_center.router,
    prefix="/command-center",
    tags=["Command Center"],
)
