import 'package:dio/dio.dart';
import 'package:fleet_monitor/constant/api.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/constant/preferences_key.dart';
import 'package:fleet_monitor/networks/network_api.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';

/// Renders a human-readable street address for a lat/lng instead of the raw
/// decimal pair like "30.88321, 75.83512". Falls back to the lat/lng on
/// geocoder errors (no internet, throttled, etc).
///
/// Caches results in-memory across the app lifetime keyed by a coarse
/// 4-decimal rounding (~11 m granularity) — same parked car asked from
/// 20 different places won't hit the geocoder repeatedly.
class LiveAddressText extends StatefulWidget {
  const LiveAddressText({
    super.key,
    required this.latitude,
    required this.longitude,
    this.style,
    this.maxLines = 2,
    this.placeholderText,
    this.initialAddress,
    this.onAddressChanged,
  });

  final double latitude;
  final double longitude;
  final TextStyle? style;
  final int maxLines;
  final String? placeholderText;

  /// Fires (post-frame) whenever the RESOLVED street changes, with the full
  /// string. Lets a parent decide layout from the real text — e.g. the
  /// vehicle card shows its "full address" info button only when this text
  /// is actually too long for the card. Never fires for the lat/lng
  /// fallback: coordinates are short, nothing to expand.
  final ValueChanged<String>? onAddressChanged;

  /// Address the SERVER already had for this coordinate, delivered with the
  /// vehicle row (`cached_address`). When present the street is on screen in
  /// the FIRST frame and no geocoder is called at all.
  ///
  /// This is what stops raw lat/lng appearing on a cold start: [_cache] only
  /// lives in RAM, so before this every app launch began with no addresses
  /// whatsoever and each vehicle showed its coordinates until its own lookup
  /// returned — over a slow reverse-geocode, several seconds per vehicle.
  final String? initialAddress;

  @override
  State<LiveAddressText> createState() => _LiveAddressTextState();
}

class _LiveAddressTextState extends State<LiveAddressText> {
  static final Map<String, String> _cache = <String, String>{};

  String _lastNotified = '';

  /// Post-frame so a synchronous seed in initState/didUpdateWidget can't
  /// call the parent's setState mid-build.
  void _notifyAddress() {
    final cb = widget.onAddressChanged;
    final value = _resolved ?? '';
    if (cb == null || value.isEmpty || value == _lastNotified) return;
    _lastNotified = value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(value);
    });
  }

  // In-flight lookups shared across widget instances. A Map of futures (not
  // a Set of keys) so that when multiple list cells of the same vehicle
  // render at once, the late instances await the SAME future and still get
  // the result instead of returning early and staying on raw lat/lng.
  static final Map<String, Future<String>> _inFlight =
      <String, Future<String>>{};

  String? _resolved;

  /// ~110 m bucket, matching the server's own address cache.
  ///
  /// This was 4 decimals (~11 m). A vehicle at 11 km/h crosses that every few
  /// seconds, so a moving vehicle minted a new key on almost every fix and
  /// never reused anything - which is what put raw lat/lng on screen while the
  /// next lookup ran.
  String _cacheKey(double lat, double lng) {
    return '${lat.toStringAsFixed(3)},${lng.toStringAsFixed(3)}';
  }

  @override
  void initState() {
    super.initState();
    _seedFromServer();
    _notifyAddress();
    _resolveAddress();
  }

  /// Adopt the server's address before the first paint, and share it through
  /// [_cache] so every other cell on the same coordinate skips the geocoder
  /// too. Done synchronously in [initState] — an async hop here would still
  /// let one frame of raw coordinates through, which is the whole bug.
  void _seedFromServer() {
    final seed = widget.initialAddress?.trim() ?? '';
    if (seed.isEmpty) return;
    if (widget.latitude == 0 && widget.longitude == 0) return;
    _cache.putIfAbsent(_cacheKey(widget.latitude, widget.longitude), () => seed);
    _resolved = seed;
  }

  @override
  void didUpdateWidget(covariant LiveAddressText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.latitude == widget.latitude &&
        oldWidget.longitude == widget.longitude) {
      return;
    }
    // Only look up again once the vehicle has actually left the bucket. A
    // moving vehicle pushes new coordinates every few seconds and they nearly
    // always land in the same ~110 m bucket.
    if (_cacheKey(oldWidget.latitude, oldWidget.longitude) ==
        _cacheKey(widget.latitude, widget.longitude)) {
      return;
    }
    // Deliberately NOT clearing _resolved: the previous street is still the
    // right answer 110 m ago and reads far better than the coordinates
    // flashing up for a second every time the vehicle moves. It is replaced
    // the moment the new lookup lands.
    //
    // If the refresh brought a server address for the NEW bucket, that is
    // already the answer — take it now rather than showing the old street
    // while a geocode runs.
    _seedFromServer();
    _notifyAddress();
    _resolveAddress();
  }

  Future<void> _resolveAddress() async {
    if (widget.latitude == 0 && widget.longitude == 0) {
      return;
    }

    final key = _cacheKey(widget.latitude, widget.longitude);
    final cached = _cache[key];
    if (cached != null) {
      if (mounted) setState(() => _resolved = cached);
      _notifyAddress();
      return;
    }

    final resolved = await _inFlight.putIfAbsent(
      key,
      () => _lookupAddress(widget.latitude, widget.longitude, key)
          .whenComplete(() => _inFlight.remove(key)),
    );

    // Guard against a stale-async overwrite: this State may have been
    // recycled to different coords while the shared lookup was running.
    // Only apply the result if it still matches the CURRENT position.
    if (resolved.isNotEmpty &&
        mounted &&
        key == _cacheKey(widget.latitude, widget.longitude)) {
      setState(() => _resolved = resolved);
      _notifyAddress();
    }
  }

  /// Runs the actual hybrid lookup for one coordinate bucket. Exactly one
  /// of these runs per key at a time (see [_inFlight]); returns '' when
  /// neither the server nor the native geocoder produced an address.
  static Future<String> _lookupAddress(
      double lat, double lng, String key) async {
    // Hybrid resolver:
    //  1. Try server-side /api/geocodeAddress (single source of truth so
    //     web users see the SAME string mobile shows). Bounded 2 s so a
    //     dead endpoint doesn't block the UI.
    //  2. If server fails (404, timeout, network), fall back to the
    //     native Flutter geocoder so the user never sees raw lat/lng.
    //  3. Push the locally-resolved address back to /api/cacheAddress
    //     so the web map can later read it.
    var resolved = '';
    try {
      final token = await LocalStorage.readValue(PreferencesKey.token) ?? '';
      if (token.isNotEmpty) {
        final response = await NetworkApi().sendRequest.post(
          AppUrl.geocodeAddress,
          data: FormData.fromMap(<String, dynamic>{
            'lat': lat,
            'lng': lng,
          }),
          options: NetworkApi.buildOptions(authToken: token),
        );
        final body = response.data;
        if (body is Map &&
            body['flag'] == 1 &&
            body['data'] is Map &&
            body['data']['address'] is String &&
            (body['data']['address'] as String).trim().isNotEmpty) {
          resolved = (body['data']['address'] as String).trim();
        }
      }
    } catch (_) {
      // Server unreachable / endpoint not deployed yet — fall through to
      // native geocoder.
    }

    // Native geocoder fallback. Slightly different wording than server
    // (Google data vs Nominatim) but at least the user sees a real
    // address instead of "30.8197, 75.8587". On success we also push the
    // address to the server cache so the web map converges over time.
    if (resolved.isEmpty) {
      try {
        final placemarks = await placemarkFromCoordinates(lat, lng);
        if (placemarks.isNotEmpty) {
          final p = placemarks.first;
          // POI-resistant build. On both Android and iOS the platform
          // geocoder puts the nearest business name in `p.name` AND often
          // in `p.subLocality` too (India OSM/Google: shop owners tag a
          // business — e.g. "Planifry" — as the locality). So:
          //   • never use p.name
          //   • require a real CITY/STATE anchor (locality OR
          //     administrativeArea). Without one we'd only have a street
          //     or a POI token → better to show the coordinate than a
          //     misleading single word.
          //   • keep subLocality only WITH a city, never standing alone.
          final street = (p.street ?? '').trim();
          final subLocality = (p.subLocality ?? '').trim();
          final locality = (p.locality ?? '').trim();
          final subAdmin = (p.subAdministrativeArea ?? '').trim();
          final admin = (p.administrativeArea ?? '').trim();

          final hasAnchor = subLocality.isNotEmpty ||
              locality.isNotEmpty ||
              subAdmin.isNotEmpty ||
              admin.isNotEmpty;
          if (hasAnchor) {
            final cityOrTehsil = locality.isNotEmpty ? locality : subAdmin;
            final parts = <String>[
              if (street.isNotEmpty) street,
              if (subLocality.isNotEmpty) subLocality,
              if (cityOrTehsil.isNotEmpty) cityOrTehsil,
              if (admin.isNotEmpty) admin,
            ];
            final cleaned = <String>[];
            for (final part in parts) {
              if (part.trim().length < 2) continue;
              if (cleaned.isNotEmpty &&
                  cleaned.last.toLowerCase() == part.toLowerCase()) {
                continue;
              }
              cleaned.add(part.trim());
            }
            resolved = cleaned.join(', ');
            if (resolved.isNotEmpty) {
              _pushAddressToServer(lat, lng, resolved);
            }
          }
        }
      } catch (_) {
        // Both server and native geocoder failed — UI shows lat/lng.
      }
    }

    if (resolved.isNotEmpty) {
      _cache[key] = resolved;
    }
    return resolved;
  }

  /// Background push to /api/cacheAddress when the native geocoder
  /// resolved an address that the server hadn't cached yet. Lets the web
  /// map eventually read the same string. Fire-and-forget.
  static final Set<String> _pushedKeys = <String>{};
  static Future<void> _pushAddressToServer(
      double lat, double lng, String address) async {
    final key = '${lat.toStringAsFixed(4)},${lng.toStringAsFixed(4)}';
    if (_pushedKeys.contains(key)) return;
    _pushedKeys.add(key);
    try {
      final token = await LocalStorage.readValue(PreferencesKey.token) ?? '';
      if (token.isEmpty) return;
      await NetworkApi().sendRequest.post(
        AppUrl.cacheAddress,
        data: FormData.fromMap(<String, dynamic>{
          'lat': lat,
          'lng': lng,
          'address': address,
        }),
        options: NetworkApi.buildOptions(authToken: token),
      );
    } catch (_) {
      _pushedKeys.remove(key); // allow retry next app run
    }
  }

  @override
  Widget build(BuildContext context) {
    final fallback = widget.placeholderText ??
        '${widget.latitude.toStringAsFixed(4)}, ${widget.longitude.toStringAsFixed(4)}';
    return Text(
      _resolved ?? fallback,
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}
