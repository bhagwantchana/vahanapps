class AppUrl {
  static const String baseUrl = 'https://vahanconnect.com/api/';
  static const String login = '${baseUrl}login';
  static const String logout = '${baseUrl}logout';
  static const String dashboard = '${baseUrl}dashboard';
  static const String vehicleList = '${baseUrl}vehicleList';
  static const String vehicleTrack = '${baseUrl}vehicleTrack';
  static const String updateVehicleSettings = '${baseUrl}updateVehicleSettings';
  static const String engineCommand = '${baseUrl}engineCommand';
  static const String alerts = '${baseUrl}alerts';
  static const String markAlertRead = '${baseUrl}markAlertRead';
  static const String myProfile = '${baseUrl}myProfile';
  static const String updateProfile = '${baseUrl}profileUpdate';
  static const String changePassword = '${baseUrl}changePassword';
  static const String saveFcmToken = '${baseUrl}saveFcmToken';
  static const String setVoicePref = '${baseUrl}setVoicePref';
  static const String deviceHealth = '${baseUrl}deviceHealth';
  static const String positionAt = '${baseUrl}positionAt';
  static const String createLiveShare = '${baseUrl}createLiveShare';
  static const String tripHistory = '${baseUrl}tripHistory';
  static const String drivers = '${baseUrl}drivers';
  static const String assignDriver = '${baseUrl}assignDriver';
  static const String driverSessions = '${baseUrl}driverSessions';
  static const String startDriverSession = '${baseUrl}startDriverSession';
  static const String endDriverSession = '${baseUrl}endDriverSession';
  static const String documents = '${baseUrl}documents';
  static const String maintenance = '${baseUrl}maintenance';
  static const String vehicleCareMeta = '${baseUrl}vehicleCareMeta';
  static const String reports = '${baseUrl}reports';
  static const String panicAlert = '${baseUrl}panicAlert';
  /// Push the resolved address for a coordinate (legacy — used as
  /// a fallback / backfill path if the geocode endpoint is unreachable).
  static const String cacheAddress = '${baseUrl}cacheAddress';
  /// Reverse-geocode a single coordinate via the server. Server resolves
  /// via Nominatim (with cache) so mobile AND web map ALWAYS render the
  /// SAME string for the same coord — schools/customers on the web see
  /// the identical address as mobile drivers do.
  static const String geocodeAddress = '${baseUrl}geocodeAddress';

  /// Public (token-less) update gate — hit on every cold start, before login.
  static const String appVersion = '${baseUrl}appVersion';

  // SSE / live stream endpoint exposed by the Node tracking server on its
  // HTTP port (default 5101). When subscribed, the server pushes one
  // `vehicle` event per GPS fix for every vehicle the user has access to.
  // Polling stays as a fallback if the SSE connection ever drops.
  // Goes through the SITE's HTTPS (443), reverse-proxied to the tracking
  // server's 5101 by nginx. Hitting :5101 directly could never work: that
  // listener is plain HTTP (Express app.listen, no TLS) so an https:// request
  // failed the handshake even when the port was open — and mobile carriers
  // routinely block non-standard ports anyway. Every SSE connection was
  // therefore dying silently and every client fell back to 4-second polling.
  static const String liveStreamUrl = 'https://vahanconnect.com/live/stream';

  /// Admin-managed help/support contacts. Returns {emails:[...], phones:[...]}.
  /// Updated from superadmin → Settings → Help & Support Contacts, so the
  /// app can change support details without a release.
  static const String supportContacts = '${baseUrl}supportContacts';

  /// World POIs near a point (petrol pumps / EV / tolls / speed cameras /
  /// traffic lights) from tbl_pois (OpenStreetMap import). Sorted by
  /// distance from the given lat/lng — normally the vehicle's position.
  static const String nearbyPois = '${baseUrl}nearbyPois';

  // Sub-user feature endpoints (primary customer only).
  static const String createSubUser = '${baseUrl}createSubUser';
  static const String listSubUsers = '${baseUrl}listSubUsers';
  static const String deleteSubUser = '${baseUrl}deleteSubUser';
  static const String resetSubUserPassword = '${baseUrl}resetSubUserPassword';
  static const String setSubUserViewMode = '${baseUrl}setSubUserViewMode';
  static const String assignVehiclesToSubUser =
      '${baseUrl}assignVehiclesToSubUser';
  static const String unassignVehicleFromSubUser =
      '${baseUrl}unassignVehicleFromSubUser';
  static const String subUserAssignments = '${baseUrl}subUserAssignments';
  static const String subUserShareLink = '${baseUrl}subUserShareLink';

  /// "Mera Stop" / ETA-to-stop. Parents on a route share ONE login, so the
  /// chosen stop lives on the PHONE (SharedPreferences) and the alert
  /// subscription is keyed by this phone's FCM token, never the account.
  static const String routeStops = '${baseUrl}routeStops';
  static const String dayTimeline = '${baseUrl}dayTimeline';
  static const String stopVisitReport = '${baseUrl}stopVisitReport';
  static const String safetySummary = '${baseUrl}safetySummary';
  static const String stopEta = '${baseUrl}stopEta';
  static const String setStopAlert = '${baseUrl}setStopAlert';
  static const String saveParentPin = '${baseUrl}saveParentPin';
  static const String deleteParentPin = '${baseUrl}deleteParentPin';
  static const String skipStopToday = '${baseUrl}skipStopToday';
  static const String busDelayStatus = '${baseUrl}busDelayStatus';
  static const String broadcastBusDelay = '${baseUrl}broadcastBusDelay';
  static const String rechargeOptions = '${baseUrl}rechargeOptions';
  static const String submitRechargeRequest = '${baseUrl}submitRechargeRequest';
  static const String requestAccountDeletion =
      '${baseUrl}requestAccountDeletion';
}
