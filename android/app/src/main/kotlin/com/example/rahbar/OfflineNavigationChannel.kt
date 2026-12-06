package com.example.rahbar

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.mapbox.api.directions.v5.DirectionsCriteria
import com.mapbox.api.directions.v5.models.RouteOptions
import com.mapbox.bindgen.Value
import com.mapbox.common.Cancelable
import com.mapbox.common.MapboxOptions
import com.mapbox.common.NetworkRestriction
import com.mapbox.common.TileRegionLoadOptions
import com.mapbox.common.TileStore
import com.mapbox.geojson.Point
import com.mapbox.geojson.Polygon
import com.mapbox.geojson.utils.PolylineUtils
import com.mapbox.navigation.base.extensions.applyDefaultNavigationOptions
import com.mapbox.navigation.base.options.NavigationOptions
import com.mapbox.navigation.base.options.RoutingTilesOptions
import com.mapbox.navigation.base.route.NavigationRoute
import com.mapbox.navigation.base.route.NavigationRouterCallback
import com.mapbox.navigation.base.route.RouterFailure
import com.mapbox.navigation.base.route.RouterOrigin
import com.mapbox.navigation.core.MapboxNavigation
import com.mapbox.navigation.core.MapboxNavigationProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Batch 3 Proof-of-Concept native bridge between Flutter and Mapbox Navigation SDK v3.
 *
 * Shares the exact same [TileStore] instance used by `mapbox_maps_flutter` so downloaded
 * routing tiles sit alongside offline map tiles and support offline route calculation.
 */
object OfflineNavigationChannel : MethodChannel.MethodCallHandler {
    private const val TAG = "RAHBAR_OFFLINE_NAV"
    const val METHOD_CHANNEL_NAME = "rahbar/offline_navigation"
    const val PROGRESS_CHANNEL_NAME = "rahbar/offline_navigation/progress"
    const val DEFAULT_ROUTING_REGION_ID = "lahore-gulberg-modeltown-routing-poc"

    // Same ~6km x 7km Gulberg / Model Town bounding box used in Batch 1 MapboxPocScreen.
    private const val DEFAULT_MIN_LNG = 74.3050
    private const val DEFAULT_MIN_LAT = 31.4650
    private const val DEFAULT_MAX_LNG = 74.3700
    private const val DEFAULT_MAX_LAT = 31.5300

    private val mainHandler = Handler(Looper.getMainLooper())

    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var progressEventChannel: EventChannel? = null
    private var progressSink: EventChannel.EventSink? = null
    private var activeDownloadCancelable: Cancelable? = null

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
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasRoutingRegion" -> handleHasRoutingRegion(call, result)
            "downloadRoutingRegion" -> handleDownloadRoutingRegion(call, result)
            "calculateRoute" -> handleCalculateRoute(call, result)
            "deleteRoutingRegion" -> handleDeleteRoutingRegion(call, result)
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
        val accessToken = call.argument<String>("accessToken")
        val replied = AtomicBoolean(false)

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
                    "province" to Value.valueOf("Punjab"),
                    "city" to Value.valueOf("Lahore"),
                    "zone" to Value.valueOf("Gulberg / Model Town Routing PoC")
                )
            )

            val loadOptions = TileRegionLoadOptions.Builder()
                .geometry(polygon)
                .descriptors(listOf(descriptor))
                .metadata(metadata)
                .acceptExpired(true)
                .networkRestriction(NetworkRestriction.NONE)
                .build()

            activeDownloadCancelable?.cancel()
            activeDownloadCancelable = tileStore.loadTileRegion(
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
                        activeDownloadCancelable = null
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
                            result.error(
                                "ROUTING_DOWNLOAD_FAILED",
                                "${err?.type?.name ?: "ERROR"}: ${err?.message ?: "Routing download failed"}",
                                null
                            )
                        }
                    }
                }
            )
        } catch (t: Throwable) {
            activeDownloadCancelable = null
            if (replied.compareAndSet(false, true)) {
                result.error("ROUTING_DOWNLOAD_ERROR", t.message ?: t.toString(), null)
            }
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

    private fun serializeRoutePayload(
        navigationRoute: NavigationRoute,
        routerOrigin: String
    ): String {
        val directionsRoute = navigationRoute.directionsRoute
        val encodedGeometry = directionsRoute.geometry()
            ?: throw IllegalStateException("Calculated route is missing geometry.")

        val precision =
            if (directionsRoute.routeOptions()?.geometries() == DirectionsCriteria.GEOMETRY_POLYLINE) {
                5
            } else {
                6
            }

        val points = PolylineUtils.decode(encodedGeometry, precision)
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
            activeDownloadCancelable?.cancel()
            activeDownloadCancelable = null

            val tileStore = getOrCreateSharedTileStore()
            tileStore.removeTileRegion(regionId) { expected ->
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
