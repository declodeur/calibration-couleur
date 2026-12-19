/// Version shown in the app, set by the build (GitHub Actions passes
/// --dart-define=`APP_VERSION=0.1.N`, N being the run number, as in the release tag).
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');
