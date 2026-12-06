/// App Web URL & Deep Linking configuration.
/// Both URLs must be in Supabase > Authentication > URL Configuration > Redirect URLs.
const String appWebUrl = 'https://musical-arithmetic-dbdd3b.netlify.app';
const String appRedirectUrl = 'https://musical-arithmetic-dbdd3b.netlify.app/auth/callback';

/// Build-time environment: 'dev' or 'production'.
/// Set via `--dart-define=API_ENVIRONMENT=dev`
const String apiEnvironment = String.fromEnvironment('API_ENVIRONMENT', defaultValue: 'production');

const String _prodBaseUrl = 'https://wackysmart-forecast.onrender.com';

/// Android emulator only. On a real phone pass your laptop's LAN address with
/// `--dart-define=API_BASE_URL=http://192.168.x.x:8000`.
const String _devBaseUrl = 'http://10.0.2.2:8000';

/// FastAPI forecast server. `--dart-define=API_BASE_URL=...` wins over the environment.
String get resolvedApiBaseUrl {
  const customUrl = String.fromEnvironment('API_BASE_URL');
  if (customUrl.isNotEmpty) return customUrl;
  switch (apiEnvironment.toLowerCase()) {
    case 'dev':
    case 'development':
      return _devBaseUrl;
    default:
      return _prodBaseUrl;
  }
}

/// Key for the forecast server. There is deliberately NO default: pass it with
/// `--dart-define=FORECAST_API_KEY=...`. Any key built into an app can be read
/// from the APK, so the server should also check the user's Supabase token.
/// The old built-in key was exposed and must be rotated on the server.
const String forecastApiKey = String.fromEnvironment('FORECAST_API_KEY');

/// Drivers sign in with a short username (e.g. `driver1`) on the driver
/// login screen. Supabase auth needs an email, so a username without an
/// "@" is turned into `<username>@<this domain>`. Customers may not register
/// with this domain, and the driver screens check profiles.role, not the domain.
const String driverUsernameEmailDomain = 'driver.wackysmart.app';
