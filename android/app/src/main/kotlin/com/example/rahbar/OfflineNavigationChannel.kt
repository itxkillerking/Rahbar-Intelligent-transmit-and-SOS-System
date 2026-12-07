package com.example.rahbar

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.os.storage.StorageManager
import android.util.Log
import com.mapbox.api.directions.v5.DirectionsCriteria
import com.mapbox.api.directions.v5.models.RouteOptions
import com.mapbox.bindgen.Value
import com.mapbox.common.Cancelable
import com.mapbox.common.MapboxOptions
import com.mapbox.common.NetworkRestriction
import com.mapbox.common.TileRegionLoadOptions
import com.mapbox.common.TileStore
import com.mapbox.common.location.Location
import com.mapbox.geojson.Point
import com.mapbox.geojson.Polygon
import com.mapbox.geojson.utils.PolylineUtils
import com.mapbox.navigation.base.ExperimentalPreviewMapboxNavigationAPI
import com.mapbox.navigation.base.extensions.applyDefaultNavigationOptions
import com.mapbox.navigation.base.options.NavigationOptions
import com.mapbox.navigation.base.options.RoutingTilesOptions
import com.mapbox.navigation.base.route.NavigationRoute
import com.mapbox.navigation.base.route.NavigationRouterCallback
import com.mapbox.navigation.base.route.RouterFailure
import com.mapbox.navigation.base.route.RouterOrigin
import com.mapbox.navigation.base.trip.model.RouteProgress
import com.mapbox.navigation.core.MapboxNavigation
import com.mapbox.navigation.core.MapboxNavigationProvider
import com.mapbox.navigation.core.directions.session.RoutesExtra
import com.mapbox.navigation.core.directions.session.RoutesObserver
import com.mapbox.navigation.core.replay.history.ReplayEventLocation
import com.mapbox.navigation.core.replay.history.ReplayEventUpdateLocation
import com.mapbox.navigation.core.replay.route.ReplayRouteMapper
import com.mapbox.navigation.core.reroute.RerouteController
import com.mapbox.navigation.core.reroute.RerouteState
import com.mapbox.navigation.core.trip.session.LocationMatcherResult
import com.mapbox.navigation.core.trip.session.LocationObserver
import com.mapbox.navigation.core.trip.session.OffRouteObserver
import com.mapbox.navigation.core.trip.session.RouteProgressObserver
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.pow

/**
 * Batch 3 & 3B Proof-of-Concept native bridge between Flutter and Mapbox Navigation SDK v3.
 *
 * Shares the exact same [TileStore] instance used by `mapbox_maps_flutter` so downloaded
 * routing tiles support offline route calculation, simulated replay guidance, off-route
 * detection, and automatic offline rerouting without starting a real Android location FGS.
 */
@OptIn(ExperimentalPreviewMapboxNavigationAPI::class)
object OfflineNavigationChannel : MethodChannel.MethodCallHandler {
    private const val TAG = "RAHBAR_OFFLINE_NAV"
    const val METHOD_CHANNEL_NAME = "rahbar/offline_navigation"
    const val PROGRESS_CHANNEL_NAME = "rahbar/offline_navigation/progress"
    const val EVENTS_CHANNEL_NAME = "rahbar/offline_navigation/events"
    const val DEFAULT_ROUTING_REGION_ID = "lahore-gulberg-modeltown-routing-poc"

    // Same ~6km x 7km Gulberg / Model Town bounding box used in Batch 1 MapboxPocScreen.
    private const val DEFAULT_MIN_LNG = 74.3050
    private const val DEFAULT_MIN_LAT = 31.4650
    private const val DEFAULT_MAX_LNG = 74.3700
    private const val DEFAULT_MAX_LAT = 31.5300

    // Safe interior bounds (~1km margin from tile border) for off-route simulation.
    private const val SAFE_OFF_ROUTE_MIN_LNG = 74.3150
    private const val SAFE_OFF_ROUTE_MAX_LNG = 74.3600
    private const val SAFE_OFF_ROUTE_MIN_LAT = 31.4750
    private const val SAFE_OFF_ROUTE_MAX_LAT = 31.5200

    private val mainHandler = Handler(Looper.getMainLooper())
    private val replayRouteMapper = ReplayRouteMapper()

    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var progressEventChannel: EventChannel? = null
    private var eventsEventChannel: EventChannel? = null
    private var progressSink: EventChannel.EventSink? = null
    private var eventsSink: EventChannel.EventSink? = null
    private val activeRoutingDownloads = ConcurrentHashMap<String, Cancelable>()

    private var lastCalculatedRoutes: List<NavigationRoute> = emptyList()
    private var lastRoutePoints: List<Point> = emptyList()
    private var lastEnhancedPoint: Point? = null
    private var currentRouteVersion: Int = 0
    private var isTripActive: Boolean = false
    private var isOffRouteCurrently: Boolean = false
    private var awaitingRerouteReplaySwitch: Boolean = false
    private var lastRerouteRouterOrigin: String? = null
    private var observersRegisteredOn: MapboxNavigation? = null

    private val routeProgressObserver = RouteProgressObserver { progress ->
        if (!isTripActive) return@RouteProgressObserver
        emitRouteProgress(progress)
    }

    private val locationObserver = object : LocationObserver {
        override fun onNewRawLocation(rawLocation: Location) {
            // Replay/matcher location is used for map puck consistency.
        }

        override fun onNewLocationMatcherResult(locationMatcherResult: LocationMatcherResult) {
            val loc = locationMatcherResult.enhancedLocation
            lastEnhancedPoint = Point.fromLngLat(loc.longitude, loc.latitude)
            if (!isTripActive) return
            emitEvent(
                hashMapOf(
                    "type" to "location_update",
                    "latitude" to loc.latitude,
                    "longitude" to loc.longitude,
                    "isOffRoad" to locationMatcherResult.isOffRoad
                )
            )
        }
    }

    private val offRouteObserver = OffRouteObserver { isOffRoute ->
        if (!isTripActive) return@OffRouteObserver
        val wasOffRoute = isOffRouteCurrently
        isOffRouteCurrently = isOffRoute
        if (!wasOffRoute && isOffRoute) {
            emitEvent(
                hashMapOf(
                    "type" to "route_deviation",
                    "eventType" to "route_deviation",
                    "isOffRoute" to true,
                    "routeVersionBefore" to currentRouteVersion,
                    "latitude" to lastEnhancedPoint?.latitude(),
                    "longitude" to lastEnhancedPoint?.longitude(),
                    "occurredAtUtc" to currentUtcIso8601()
                )
            )
        }
    }

    private val rerouteStateObserver = RerouteController.RerouteStateObserver { state ->
        if (!isTripActive) return@RerouteStateObserver
        val payload = hashMapOf<String, Any?>(
            "type" to "reroute_state",
            "occurredAtUtc" to currentUtcIso8601()
        )
        when (state) {
            is RerouteState.Idle -> {
                payload["state"] = "IDLE"
            }
            is RerouteState.FetchingRoute -> {
                payload["state"] = "FETCHING_ROUTE"
            }
            is RerouteState.RouteFetched -> {
                lastRerouteRouterOrigin = state.routerOrigin
                payload["state"] = "ROUTE_FETCHED"
                payload["routerOrigin"] = state.routerOrigin
            }
            is RerouteState.Failed -> {
                awaitingRerouteReplaySwitch = false
                payload["state"] = "FAILED"
                payload["message"] = state.message
            }
            is RerouteState.Interrupted -> {
                payload["state"] = "INTERRUPTED"
            }
            else -> {
                payload["state"] = state.toString()
            }
        }
        emitEvent(payload)
    }

    private val routesObserver = RoutesObserver { result ->
        if (!isTripActive) return@RoutesObserver
        if (result.reason == RoutesExtra.ROUTES_UPDATE_REASON_REROUTE &&
            result.navigationRoutes.isNotEmpty()
        ) {
            val newRoutes = result.navigationRoutes
            val primaryRoute = newRoutes.first()
            val prevVersion = currentRouteVersion
            currentRouteVersion = prevVersion + 1
            lastCalculatedRoutes = newRoutes
            lastRoutePoints = decodeRoutePoints(primaryRoute)

            val origin = (lastRerouteRouterOrigin ?: primaryRoute.origin)
                .ifBlank { RouterOrigin.OFFLINE }
            lastRerouteRouterOrigin = null

            val routeJson = serializeRoutePayload(primaryRoute, origin)
            emitEvent(
                hashMapOf(
                    "type" to "route_recalculated",
                    "eventType" to "route_recalculated",
                    "routeVersionBefore" to prevVersion,
                    "routeVersionAfter" to currentRouteVersion,
                    "routerOrigin" to origin,
                    "distanceMeters" to (primaryRoute.directionsRoute.distance() ?: 0.0),
                    "durationSeconds" to (primaryRoute.directionsRoute.duration() ?: 0.0),
                    "routePayloadJson" to routeJson,
                    "occurredAtUtc" to currentUtcIso8601()
                )
            )

            if (awaitingRerouteReplaySwitch && MapboxNavigationProvider.isCreated()) {
                awaitingRerouteReplaySwitch = false
                val nav = MapboxNavigationProvider.retrieve()
                val reroutedEvents =
                    replayRouteMapper.mapDirectionsRouteGeometry(primaryRoute.directionsRoute)
                if (reroutedEvents.isNotEmpty()) {
                    val replayer = nav.mapboxReplayer
                    replayer.stop()
                    replayer.clearEvents()
                    replayer.pushEvents(reroutedEvents)
                    replayer.playbackSpeed(1.5)
                    replayer.playFirstLocation()
                    replayer.play()
                }
            }
        }
    }

    fun registerWith(context: Context, binaryMessenger: BinaryMessenger) {
        appContext = context.applicationContext

        methodChannel?.setMethodCallHandler(null)
        methodChannel = MethodChannel(binaryMessenger, METHOD_CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }

        progressEventChannel?.setStreamHandler(null)
        progressEventChannel = EventChannel(binaryMessenger, PROGRESS_CHANNEL_NAME).also {
            it.setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        progressSink = events
                    }

                    override fun onCancel(arguments: Any?) {
                        progressSink = null
                    }
                }
            )
        }

        eventsEventChannel?.setStreamHandler(null)
        eventsEventChannel = EventChannel(binaryMessenger, EVENTS_CHANNEL_NAME).also {
            it.setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        eventsSink = events
                    }

                    override fun onCancel(arguments: Any?) {
                        eventsSink = null
                    }
                }
            )
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasRoutingRegion" -> handleHasRoutingRegion(call, result)
            "listRoutingRegions" -> handleListRoutingRegions(call, result)
            "downloadRoutingRegion" -> handleDownloadRoutingRegion(call, result)
            "cancelRoutingDownload" -> handleCancelRoutingDownload(call, result)
            "calculateRoute" -> handleCalculateRoute(call, result)
            "deleteRoutingRegion" -> handleDeleteRoutingRegion(call, result)
            "getDeviceStorageInfo" -> handleGetDeviceStorageInfo(result)
            "isActiveNetworkMetered" -> handleIsActiveNetworkMetered(result)
            "startSimulatedTrip" -> handleStartSimulatedTrip(call, result)
            "simulateOffRoute" -> handleSimulateOffRoute(call, result)
            "stopSimulatedTrip" -> handleStopSimulatedTrip(result)
            else -> result.notImplemented()
        }
    }

    private val sharedTileStore: TileStore by lazy {
        TileStore.create()
    }

    private fun getOrCreateSharedTileStore(): TileStore = sharedTileStore

    private fun ensureNavigation(tokenOverride: String?): MapboxNavigation {
        val context = appContext
            ?: throw IllegalStateException("OfflineNavigationChannel is not attached to Android Context.")

        if (!tokenOverride.isNullOrBlank() && MapboxOptions.accessToken.isBlank()) {
            MapboxOptions.accessToken = tokenOverride
        }
        if (MapboxOptions.accessToken.isBlank()) {
            throw IllegalStateException(
                "Mapbox ACCESS_TOKEN is missing. Launch with --dart-define=ACCESS_TOKEN=pk..."
            )
        }

        val tileStore = getOrCreateSharedTileStore()
        if (MapboxNavigationProvider.isCreated()) {
            return MapboxNavigationProvider.retrieve()
        }

        val routingTilesOptions = RoutingTilesOptions.Builder()
            .tileStore(tileStore)
            .build()
        val navigationOptions = NavigationOptions.Builder(context)
            .routingTilesOptions(routingTilesOptions)
            .build()

        Log.i(TAG, "Creating MapboxNavigation instance with shared TileStore.")
        return MapboxNavigationProvider.create(navigationOptions)
    }

    private fun handleHasRoutingRegion(call: MethodCall, result: MethodChannel.Result) {
        val regionId = call.argument<String>("regionId") ?: DEFAULT_ROUTING_REGION_ID
        val replied = AtomicBoolean(false)

        try {
            val tileStore = getOrCreateSharedTileStore()
            tileStore.getTileRegion(regionId) { expected ->
                mainHandler.post {
                    if (!replied.compareAndSet(false, true)) return@post
                    if (expected.isValue) {
                        val region = expected.value
                        if (region != null) {
                            result.success(
                                hashMapOf(
                                    "exists" to (region.completedResourceCount > 0),
                                    "regionId" to region.id,
                                    "completedResourceCount" to region.completedResourceCount,
                                    "requiredResourceCount" to region.requiredResourceCount,
                                    "completedResourceSize" to region.completedResourceSize
                                )
                            )
                        } else {
                            result.success(hashMapOf("exists" to false, "regionId" to regionId))
                        }
                    } else {
                        val err = expected.error
                        if (err?.type?.name == "DOES_NOT_EXIST") {
                            result.success(hashMapOf("exists" to false, "regionId" to regionId))
                        } else {
                            result.error(
                                "TILE_REGION_CHECK_FAILED",
                                "${err?.type?.name ?: "ERROR"}: ${err?.message ?: "Unknown error"}",
                                null
                            )
                        }
                    }
                }
            }
        } catch (t: Throwable) {
            if (replied.compareAndSet(false, true)) {
                result.error("TILE_REGION_CHECK_ERROR", t.message ?: t.toString(), null)
            }
        }
    }

    private fun handleDownloadRoutingRegion(call: MethodCall, result: MethodChannel.Result) {
        val regionId = call.argument<String>("regionId") ?: DEFAULT_ROUTING_REGION_ID
        val minLng = call.argument<Double>("minLng") ?: DEFAULT_MIN_LNG
        val minLat = call.argument<Double>("minLat") ?: DEFAULT_MIN_LAT
        val maxLng = call.argument<Double>("maxLng") ?: DEFAULT_MAX_LNG
        val maxLat = call.argument<Double>("maxLat") ?: DEFAULT_MAX_LAT
        val wifiOnly = call.argument<Boolean>("wifiOnly") ?: false
        val province = call.argument<String>("province") ?: "Punjab"
        val city = call.argument<String>("city") ?: "Lahore"
        val zone = call.argument<String>("zone") ?: "Gulberg / Model Town Routing PoC"
        val accessToken = call.argument<String>("accessToken")
        val replied = AtomicBoolean(false)

        if (activeRoutingDownloads.keys.any { it != regionId }) {
            result.error(
                "ROUTING_DOWNLOAD_BUSY",
                "Another routing download is already in progress.",
                null
            )
            return
        }

        try {
            val navigation = ensureNavigation(accessToken)
            val tileStore = getOrCreateSharedTileStore()
            val descriptor = navigation.tilesetDescriptorFactory.getLatest()

            val ring = listOf(
                Point.fromLngLat(minLng, minLat),
                Point.fromLngLat(maxLng, minLat),
                Point.fromLngLat(maxLng, maxLat),
                Point.fromLngLat(minLng, maxLat),
                Point.fromLngLat(minLng, minLat)
            )
            val polygon = Polygon.fromLngLats(listOf(ring))

            val metadata = Value.valueOf(
                hashMapOf(
                    "province" to Value.valueOf(province),
                    "city" to Value.valueOf(city),
                    "zone" to Value.valueOf(zone)
                )
            )

            val networkRestriction = if (wifiOnly) {
                NetworkRestriction.DISALLOW_EXPENSIVE
            } else {
                NetworkRestriction.NONE
            }

            val loadOptions = TileRegionLoadOptions.Builder()
                .geometry(polygon)
                .descriptors(listOf(descriptor))
                .metadata(metadata)
                .acceptExpired(true)
                .networkRestriction(networkRestriction)
                .build()

            activeRoutingDownloads.remove(regionId)?.cancel()
            val cancelable = tileStore.loadTileRegion(
                regionId,
                loadOptions,
                { progress ->
                    val required = progress.requiredResourceCount
                    val completed = progress.completedResourceCount
                    val fraction = if (required > 0L) {
                        (completed.toDouble() / required.toDouble()).coerceIn(0.0, 1.0)
                    } else {
                        0.0
                    }
                    mainHandler.post {
                        progressSink?.success(
                            hashMapOf(
                                "regionId" to regionId,
                                "completedResourceCount" to completed,
                                "requiredResourceCount" to required,
                                "completedResourceSize" to progress.completedResourceSize,
                                "erroredResourceCount" to progress.erroredResourceCount,
                                "progress" to fraction
                            )
                        )
                    }
                },
                { expected ->
                    mainHandler.post {
                        activeRoutingDownloads.remove(regionId)
                        if (!replied.compareAndSet(false, true)) return@post
                        if (expected.isValue) {
                            val region = expected.value
                            if (region != null) {
                                result.success(
                                    hashMapOf(
                                        "regionId" to region.id,
                                        "completedResourceCount" to region.completedResourceCount,
                                        "requiredResourceCount" to region.requiredResourceCount,
                                        "completedResourceSize" to region.completedResourceSize
                                    )
                                )
                            } else {
                                result.error(
                                    "ROUTING_DOWNLOAD_EMPTY",
                                    "Routing tile download completed without region details.",
                                    null
                                )
                            }
                        } else {
                            val err = expected.error
                            val errType = err?.type?.name ?: "ERROR"
                            val code = if (errType == "CANCELED") {
                                "ROUTING_DOWNLOAD_CANCELED"
                            } else {
                                "ROUTING_DOWNLOAD_FAILED"
                            }
                            result.error(
                                code,
                                "$errType: ${err?.message ?: "Routing download failed"}",
                                null
                            )
                        }
                    }
                }
            )
            activeRoutingDownloads[regionId] = cancelable
        } catch (t: Throwable) {
            activeRoutingDownloads.remove(regionId)
            if (replied.compareAndSet(false, true)) {
                result.error("ROUTING_DOWNLOAD_ERROR", t.message ?: t.toString(), null)
            }
        }
    }

    private fun handleListRoutingRegions(call: MethodCall, result: MethodChannel.Result) {
        val filterIds = call.argument<List<String>>("regionIds")?.toSet()
        val replied = AtomicBoolean(false)

        try {
            val tileStore = getOrCreateSharedTileStore()
            tileStore.getAllTileRegions { expected ->
                mainHandler.post {
                    if (!replied.compareAndSet(false, true)) return@post
                    if (expected.isValue) {
                        val regions = expected.value.orEmpty()
                        val formatter = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
                            timeZone = TimeZone.getTimeZone("UTC")
                        }
                        val mapped = regions
                            .filter { region -> filterIds == null || filterIds.contains(region.id) }
                            .map { region ->
                                hashMapOf<String, Any?>(
                                    "regionId" to region.id,
                                    "completedResourceCount" to region.completedResourceCount,
                                    "requiredResourceCount" to region.requiredResourceCount,
                                    "completedResourceSize" to region.completedResourceSize,
                                    "expiresIso" to region.expires?.let { formatter.format(it) }
                                )
                            }
                        result.success(mapped)
                    } else {
                        val err = expected.error
                        result.error(
                            "LIST_ROUTING_REGIONS_FAILED",
                            "${err?.type?.name ?: "ERROR"}: ${err?.message ?: "Failed listing TileStore regions"}",
                            null
                        )
                    }
                }
            }
        } catch (t: Throwable) {
            if (replied.compareAndSet(false, true)) {
                result.error("LIST_ROUTING_REGIONS_ERROR", t.message ?: t.toString(), null)
            }
        }
    }

    private fun handleCancelRoutingDownload(call: MethodCall, result: MethodChannel.Result) {
        val regionId = call.argument<String>("regionId")
        var canceledCount = 0

        if (regionId != null) {
            val cancelable = activeRoutingDownloads.remove(regionId)
            if (cancelable != null) {
                cancelable.cancel()
                canceledCount = 1
            }
        } else {
            val keys = activeRoutingDownloads.keys.toList()
            for (key in keys) {
                activeRoutingDownloads.remove(key)?.cancel()
                canceledCount++
            }
        }

        result.success(
            hashMapOf(
                "regionId" to regionId,
                "canceled" to (canceledCount > 0),
                "canceledCount" to canceledCount
            )
        )
    }

    private fun handleGetDeviceStorageInfo(result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.error("NO_CONTEXT", "Android Context is not attached.", null)
            return
        }

        try {
            val targetDir = context.filesDir
            val statFs = StatFs(targetDir.absolutePath)
            val totalBytes = statFs.totalBytes
            var availableBytes = statFs.availableBytes

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val allocatable = runCatching {
                    val storageManager =
                        context.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
                    storageManager?.let { sm ->
                        val uuid = sm.getUuidForPath(targetDir)
                        sm.getAllocatableBytes(uuid)
                    }
                }.getOrNull()
                if (allocatable != null && allocatable > availableBytes) {
                    availableBytes = allocatable
                }
            }

            result.success(
                hashMapOf(
                    "availableBytes" to availableBytes,
                    "totalBytes" to totalBytes,
                    "path" to targetDir.absolutePath
                )
            )
        } catch (t: Throwable) {
            result.error("STORAGE_CHECK_ERROR", t.message ?: t.toString(), null)
        }
    }

    private fun handleIsActiveNetworkMetered(result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.error("NO_CONTEXT", "Android Context is not attached.", null)
            return
        }

        try {
            val cm =
                context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm == null) {
                result.success(
                    hashMapOf(
                        "isConnected" to false,
                        "isMetered" to true,
                        "hasWifi" to false,
                        "hasEthernet" to false
                    )
                )
                return
            }

            val network = cm.activeNetwork
            val caps = if (network != null) cm.getNetworkCapabilities(network) else null
            val isConnected = caps != null &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            val hasWifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
            val hasEthernet = caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true
            val isNotMetered =
                caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == true
            val isMetered = cm.isActiveNetworkMetered || !isNotMetered

            result.success(
                hashMapOf(
                    "isConnected" to isConnected,
                    "isMetered" to isMetered,
                    "hasWifi" to hasWifi,
                    "hasEthernet" to hasEthernet
                )
            )
        } catch (t: Throwable) {
            result.error("NETWORK_CHECK_ERROR", t.message ?: t.toString(), null)
        }
    }

    private fun handleCalculateRoute(call: MethodCall, result: MethodChannel.Result) {
        val originLat = call.argument<Double>("originLat")
        val originLng = call.argument<Double>("originLng")
        val destLat = call.argument<Double>("destLat")
        val destLng = call.argument<Double>("destLng")
        val accessToken = call.argument<String>("accessToken")

        if (originLat == null || originLng == null || destLat == null || destLng == null) {
            result.error(
                "INVALID_ARGUMENTS",
                "originLat, originLng, destLat, and destLng are required.",
                null
            )
            return
        }

        val replied = AtomicBoolean(false)

        try {
            val navigation = ensureNavigation(accessToken)
            if (isTripActive) {
                stopSimulatedTripInternal(navigation)
            }

            val origin = Point.fromLngLat(originLng, originLat)
            val destination = Point.fromLngLat(destLng, destLat)

            val routeOptions = RouteOptions.builder()
                .applyDefaultNavigationOptions()
                .coordinatesList(listOf(origin, destination))
                .geometries(DirectionsCriteria.GEOMETRY_POLYLINE6)
                .overview(DirectionsCriteria.OVERVIEW_FULL)
                .build()

            navigation.requestRoutes(
                routeOptions,
                object : NavigationRouterCallback {
                    override fun onRoutesReady(
                        routes: List<NavigationRoute>,
                        @RouterOrigin routerOrigin: String
                    ) {
                        mainHandler.post {
                            if (!replied.compareAndSet(false, true)) return@post
                            val primaryRoute = routes.firstOrNull()
                            if (primaryRoute == null) {
                                result.error(
                                    "EMPTY_ROUTES",
                                    "Navigation returned zero routes ($routerOrigin).",
                                    null
                                )
                                return@post
                            }

                            try {
                                lastCalculatedRoutes = routes
                                currentRouteVersion = 1
                                lastRoutePoints = decodeRoutePoints(primaryRoute)
                                val payloadJson = serializeRoutePayload(primaryRoute, routerOrigin)
                                result.success(payloadJson)
                            } catch (t: Throwable) {
                                result.error(
                                    "ROUTE_SERIALIZE_ERROR",
                                    t.message ?: t.toString(),
                                    null
                                )
                            }
                        }
                    }

                    override fun onFailure(
                        reasons: List<RouterFailure>,
                        routeOptions: RouteOptions
                    ) {
                        mainHandler.post {
                            if (!replied.compareAndSet(false, true)) return@post
                            val reasonText = reasons.joinToString(" | ") { failure ->
                                val parts = listOfNotNull(
                                    failure.routerOrigin,
                                    failure.type,
                                    failure.message
                                )
                                parts.joinToString(": ")
                            }.ifBlank { "No router could compute the route." }
                            result.error("ROUTE_FAILED", reasonText, null)
                        }
                    }

                    override fun onCanceled(
                        routeOptions: RouteOptions,
                        @RouterOrigin routerOrigin: String
                    ) {
                        mainHandler.post {
                            if (!replied.compareAndSet(false, true)) return@post
                            result.error(
                                "ROUTE_CANCELED",
                                "Route calculation canceled ($routerOrigin).",
                                null
                            )
                        }
                    }
                }
            )
        } catch (t: Throwable) {
            if (replied.compareAndSet(false, true)) {
                result.error("ROUTE_REQUEST_ERROR", t.message ?: t.toString(), null)
            }
        }
    }

    private fun handleStartSimulatedTrip(call: MethodCall, result: MethodChannel.Result) {
        val accessToken = call.argument<String>("accessToken")
        try {
            val navigation = ensureNavigation(accessToken)
            val routes = lastCalculatedRoutes
            val primaryRoute = routes.firstOrNull()
            if (primaryRoute == null) {
                result.error(
                    "NO_ROUTE_READY",
                    "Calculate a route first before starting simulated trip.",
                    null
                )
                return
            }

            stopSimulatedTripInternal(navigation)

            registerTripObservers(navigation)
            navigation.setRerouteEnabled(true)
            isOffRouteCurrently = false
            awaitingRerouteReplaySwitch = false
            lastRerouteRouterOrigin = null
            if (currentRouteVersion <= 0) {
                currentRouteVersion = 1
            }
            if (lastRoutePoints.isEmpty()) {
                lastRoutePoints = decodeRoutePoints(primaryRoute)
            }

            // Explicit withForegroundService = false avoids location permission checks
            // and keeps NavigationNotificationService unstarted while RahbarProtectionService
            // continues running separately.
            navigation.startReplayTripSession(false)
            navigation.setNavigationRoutes(routes)

            val replayEvents =
                replayRouteMapper.mapDirectionsRouteGeometry(primaryRoute.directionsRoute)
            val replayer = navigation.mapboxReplayer
            replayer.stop()
            replayer.clearEvents()
            replayer.pushEvents(replayEvents)
            replayer.playbackSpeed(1.5)
            replayer.playFirstLocation()
            replayer.play()

            isTripActive = true
            result.success(
                hashMapOf(
                    "started" to true,
                    "routeVersion" to currentRouteVersion,
                    "replayEventsCount" to replayEvents.size,
                    "routerOrigin" to primaryRoute.origin
                )
            )
        } catch (t: Throwable) {
            result.error("START_REPLAY_ERROR", t.message ?: t.toString(), null)
        }
    }

    private fun handleSimulateOffRoute(call: MethodCall, result: MethodChannel.Result) {
        try {
            if (!MapboxNavigationProvider.isCreated() || !isTripActive) {
                result.error(
                    "TRIP_NOT_ACTIVE",
                    "Start the simulated trip before simulating an off-route event.",
                    null
                )
                return
            }

            val navigation = MapboxNavigationProvider.retrieve()
            val explicitLat = call.argument<Double>("latitude")
            val explicitLng = call.argument<Double>("longitude")

            val startPoint = if (explicitLat != null && explicitLng != null) {
                Point.fromLngLat(explicitLng, explicitLat)
            } else {
                selectOffRouteStartPoint()
            }

            // Push a realistic 10-step northbound track (~9m every 0.8s, ~40 km/h) so
            // Navigator's map-matcher registers sustained off-route travel rather than
            // filtering a single GPS jump as noise.
            val offRouteEvents = buildList {
                for (step in 0 until 10) {
                    val lat = (startPoint.latitude() + step * 0.00008)
                        .coerceIn(SAFE_OFF_ROUTE_MIN_LAT, SAFE_OFF_ROUTE_MAX_LAT)
                    val lng = (startPoint.longitude() + step * 0.00002)
                        .coerceIn(SAFE_OFF_ROUTE_MIN_LNG, SAFE_OFF_ROUTE_MAX_LNG)
                    val t = step * 0.8
                    add(
                        ReplayEventUpdateLocation(
                            t,
                            ReplayEventLocation(
                                lng,
                                lat,
                                "ReplayOffRoute",
                                t,
                                217.0,
                                5.0,
                                15.0,
                                11.1
                            )
                        )
                    )
                }
            }

            awaitingRerouteReplaySwitch = true
            val replayer = navigation.mapboxReplayer
            replayer.stop()
            replayer.clearEvents()
            replayer.pushEvents(offRouteEvents)
            replayer.playbackSpeed(1.5)
            replayer.playFirstLocation()
            replayer.play()

            result.success(
                hashMapOf(
                    "triggered" to true,
                    "startLat" to startPoint.latitude(),
                    "startLng" to startPoint.longitude(),
                    "pointsPushed" to offRouteEvents.size
                )
            )
        } catch (t: Throwable) {
            awaitingRerouteReplaySwitch = false
            result.error("SIMULATE_OFF_ROUTE_ERROR", t.message ?: t.toString(), null)
        }
    }

    private fun handleStopSimulatedTrip(result: MethodChannel.Result) {
        try {
            if (MapboxNavigationProvider.isCreated()) {
                stopSimulatedTripInternal(MapboxNavigationProvider.retrieve())
            } else {
                isTripActive = false
                isOffRouteCurrently = false
                awaitingRerouteReplaySwitch = false
            }
            result.success(hashMapOf("stopped" to true))
        } catch (t: Throwable) {
            result.error("STOP_REPLAY_ERROR", t.message ?: t.toString(), null)
        }
    }

    private fun stopSimulatedTripInternal(navigation: MapboxNavigation) {
        isTripActive = false
        isOffRouteCurrently = false
        awaitingRerouteReplaySwitch = false
        lastRerouteRouterOrigin = null

        unregisterTripObservers(navigation)
        navigation.mapboxReplayer.stop()
        navigation.mapboxReplayer.clearEvents()
        navigation.mapboxReplayer.finish()
        navigation.setNavigationRoutes(emptyList())
        navigation.stopTripSession()
    }

    private fun registerTripObservers(navigation: MapboxNavigation) {
        unregisterTripObservers(navigation)
        navigation.registerRouteProgressObserver(routeProgressObserver)
        navigation.registerLocationObserver(locationObserver)
        navigation.registerOffRouteObserver(offRouteObserver)
        navigation.registerRoutesObserver(routesObserver)
        navigation.getRerouteController()?.registerRerouteStateObserver(rerouteStateObserver)
        observersRegisteredOn = navigation
    }

    private fun unregisterTripObservers(navigation: MapboxNavigation) {
        val target = observersRegisteredOn ?: navigation
        target.unregisterRouteProgressObserver(routeProgressObserver)
        target.unregisterLocationObserver(locationObserver)
        target.unregisterOffRouteObserver(offRouteObserver)
        target.unregisterRoutesObserver(routesObserver)
        target.getRerouteController()?.unregisterRerouteStateObserver(rerouteStateObserver)
        observersRegisteredOn = null
    }

    private fun selectOffRouteStartPoint(): Point {
        val anchor = lastEnhancedPoint?.takeIf { point ->
            point.longitude() in SAFE_OFF_ROUTE_MIN_LNG..SAFE_OFF_ROUTE_MAX_LNG &&
                point.latitude() in SAFE_OFF_ROUTE_MIN_LAT..SAFE_OFF_ROUTE_MAX_LAT
        } ?: lastRoutePoints.getOrNull((lastRoutePoints.size * 0.35).toInt())
        ?: Point.fromLngLat(74.3318, 31.4950)

        // Test parallel east/west displaced coordinates + two interior Lahore corridors
        // (Garden Town Barkat Market west vs Gulberg II/Cavalry east), picking whichever
        // is farthest from all vertices of the current planned route.
        val candidates = listOf(
            Point.fromLngLat(
                (anchor.longitude() - 0.0060).coerceIn(SAFE_OFF_ROUTE_MIN_LNG, SAFE_OFF_ROUTE_MAX_LNG),
                anchor.latitude().coerceIn(SAFE_OFF_ROUTE_MIN_LAT, SAFE_OFF_ROUTE_MAX_LAT)
            ),
            Point.fromLngLat(
                (anchor.longitude() + 0.0060).coerceIn(SAFE_OFF_ROUTE_MIN_LNG, SAFE_OFF_ROUTE_MAX_LNG),
                anchor.latitude().coerceIn(SAFE_OFF_ROUTE_MIN_LAT, SAFE_OFF_ROUTE_MAX_LAT)
            ),
            Point.fromLngLat(74.3195, 31.5005), // Barkat Market / Garden Town road grid
            Point.fromLngLat(74.3535, 31.5030)  // Gulberg II / Ghalib Market road grid
        )

        if (lastRoutePoints.isEmpty()) {
            return candidates.first()
        }

        return candidates.maxByOrNull { candidate ->
            lastRoutePoints.minOf { routePt ->
                (candidate.latitude() - routePt.latitude()).pow(2) +
                    (candidate.longitude() - routePt.longitude()).pow(2)
            }
        } ?: candidates.first()
    }

    private fun emitRouteProgress(progress: RouteProgress) {
        val bannerPrimary = progress.bannerInstructions?.primary()
        val currentStepManeuver = progress.currentLegProgress?.currentStepProgress?.step?.maneuver()
        val upcomingStepManeuver = progress.currentLegProgress?.upcomingStep?.maneuver()

        val instruction = bannerPrimary?.text()?.takeIf { it.isNotBlank() }
            ?: currentStepManeuver?.instruction()?.takeIf { it.isNotBlank() }
            ?: upcomingStepManeuver?.instruction()?.takeIf { it.isNotBlank() }
            ?: "Continue along planned route"

        val stepDist = progress.currentLegProgress?.currentStepProgress?.distanceRemaining ?: 0f

        emitEvent(
            hashMapOf(
                "type" to "route_progress",
                "instruction" to instruction,
                "maneuverType" to (bannerPrimary?.type() ?: currentStepManeuver?.type()),
                "maneuverModifier" to (bannerPrimary?.modifier() ?: currentStepManeuver?.modifier()),
                "stepDistanceRemainingMeters" to stepDist.toDouble(),
                "distanceRemainingMeters" to progress.distanceRemaining.toDouble(),
                "durationRemainingSeconds" to progress.durationRemaining,
                "fractionTraveled" to progress.fractionTraveled.toDouble(),
                "progressState" to progress.currentState.name,
                "routeVersion" to currentRouteVersion
            )
        )
    }

    private fun emitEvent(event: Map<String, Any?>) {
        mainHandler.post {
            eventsSink?.success(event)
        }
    }

    private fun currentUtcIso8601(): String {
        val formatter = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        formatter.timeZone = TimeZone.getTimeZone("UTC")
        return formatter.format(Date())
    }

    private fun decodeRoutePoints(navigationRoute: NavigationRoute): List<Point> {
        val directionsRoute = navigationRoute.directionsRoute
        val encodedGeometry = directionsRoute.geometry()
            ?: throw IllegalStateException("Calculated route is missing geometry.")

        val precision =
            if (directionsRoute.routeOptions()?.geometries() == DirectionsCriteria.GEOMETRY_POLYLINE) {
                5
            } else {
                6
            }
        return PolylineUtils.decode(encodedGeometry, precision)
    }

    private fun serializeRoutePayload(
        navigationRoute: NavigationRoute,
        routerOrigin: String
    ): String {
        val directionsRoute = navigationRoute.directionsRoute
        val points = decodeRoutePoints(navigationRoute)
        val coordinatesArray = JSONArray()
        for (point in points) {
            val pair = JSONArray()
            pair.put(point.longitude())
            pair.put(point.latitude())
            coordinatesArray.put(pair)
        }

        val geometryJson = JSONObject()
            .put("type", "LineString")
            .put("coordinates", coordinatesArray)

        val root = JSONObject()
            .put("geometry", geometryJson)
            .put("distanceMeters", directionsRoute.distance() ?: 0.0)
            .put("durationSeconds", directionsRoute.duration() ?: 0.0)
            .put("routerOrigin", routerOrigin)
            .put("routeOrigin", navigationRoute.origin)
            .put("pointCount", points.size)

        return root.toString()
    }

    private fun handleDeleteRoutingRegion(call: MethodCall, result: MethodChannel.Result) {
        val regionId = call.argument<String>("regionId") ?: DEFAULT_ROUTING_REGION_ID
        val replied = AtomicBoolean(false)

        try {
            activeRoutingDownloads.remove(regionId)?.cancel()

            val tileStore = getOrCreateSharedTileStore()
            tileStore.removeTileRegion(regionId) { expected ->
                tileStore.clearAmbientCache { _ -> }
                mainHandler.post {
                    if (!replied.compareAndSet(false, true)) return@post
                    if (expected.isValue) {
                        result.success(
                            hashMapOf(
                                "regionId" to regionId,
                                "deleted" to true
                            )
                        )
                    } else {
                        val err = expected.error
                        if (err?.type?.name == "DOES_NOT_EXIST") {
                            result.success(
                                hashMapOf(
                                    "regionId" to regionId,
                                    "deleted" to false
                                )
                            )
                        } else {
                            result.error(
                                "ROUTING_DELETE_FAILED",
                                "${err?.type?.name ?: "ERROR"}: ${err?.message ?: "Delete failed"}",
                                null
                            )
                        }
                    }
                }
            }
        } catch (t: Throwable) {
            if (replied.compareAndSet(false, true)) {
                result.error("ROUTING_DELETE_ERROR", t.message ?: t.toString(), null)
            }
        }
    }
}
