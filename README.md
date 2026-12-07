# BikeNav

BikeNav is a Flutter mobile app for planning, saving, and sharing bike-friendly routes. It helps riders navigate using live location, find bike routes based on their current position, and build a community-backed network of verified paths.

## Overview

BikeNav combines standard navigation with a cyclist-specific routing experience:

- Personalized rider accounts and saved bike profiles
- Live GPS location support for navigation and ride recording
- Route planning from origin to destination with bicycle-friendly options
- Community path submissions, confirmations, and verification
- Route suggestions that can use verified rider paths when they improve the trip

The app is designed for urban and recreational cycling, with a focus on practical navigation and community-generated route quality.

## Features

### Rider accounts and bike profiles

Users can create an account, log in, and save a bike profile with:

- bike name
- bike type (city, folding, cargo, hybrid, road, etc.)
- electric bike status
- e-bike class selection

Profiles are stored locally on the device so each signed-in user keeps their personal bike settings.

### Live map navigation

The app supports:

- current location detection
- place search and destination lookup
- route planning between two points
- turn-by-turn style route guidance
- route recalculation while navigation is active
- the ability to avoid ferries when needed
- optional NYC Subway routing

The MTA schedule download is about 20 MB on first use and refreshes hourly. It is not a real-time feed, and published schedules may not include every service change.

### Community path tracking

Riders can record routes and submit them as community paths. Each path includes:

- start and end labels
- recorded GPS points
- distance and duration
- optional description
- bike type metadata
- confirmation counts from other users

Community paths are saved in SharedPreferences on the device. Submissions compare against Valhalla's primary bicycle route and up to two alternatives (Valhalla may return fewer). Each pair of recorded GPS points is sampled along its length and must be at least 70% outside the 35 m match distance of every returned Valhalla route and locally saved non-rejected path. Consecutive qualifying sections are grouped and saved as separate pending paths; sections under 30 m and the full ride as one route are not saved. The recorded ride must be at least 30 m. Paths remain pending until three other riders confirm them locally; verified paths can then be used for future navigation on that device. Paths are not synchronized to a backend or shared across devices. A Valhalla comparison checks generated routes, not whether a road is absent from Valhalla's underlying map.

### Route optimization

BikeNav can compare a standard bike route against locally saved verified community paths and prefer the path-based option when it produces a faster route.

## Tech stack

- Flutter
- Dart
- Google Maps-style map UI via Flutter Map
- Geolocation via Geolocator
- OpenStreetMap-based search and route APIs
- Local persistence using SharedPreferences

## Project Structure

```text
lib/
  main.dart                  # App entry point, map, and main navigation
  screens/
    add_path.dart            # Records and submits community paths
    community_paths.dart     # Displays and confirms community paths
    mta_subway_service.dart  # Loads and processes MTA schedule data
    path_service.dart        # Loads, saves, and compares local community paths
    route_preferences.dart   # Bike and route preference settings

test/
  community_paths_test.dart          # Tests community path features
  mta_subway_service_test.dart        # Tests MTA schedule functionality
  route_preferences_test.dart        # Tests route preference settings
  train_station_selection_test.dart  # Tests train station selection
  widget_test.dart                   # Flutter widget tests

supabase/
  migrations/                # Database migration files
```

## Prerequisites

Before running the app, make sure you have:

- Flutter SDK installed
- An Android emulator running, or a physical Android device connected via USB debugging
- Location services enabled on your device
- Internet access for map and route search requests

## Running the app

### Installation & Local Setup

1. Clone the repository:
   ```bash
   git clone https://github.com/MAMAT15/BikeNav.git
   cd BikeNav
   ```

2. Install the project dependencies:
   ```bash
   flutter pub get
   ```

3. Verify your Flutter environment:
   ```bash
   flutter doctor
   ```
   Make sure Flutter, Android toolchain, and device/emulator support are configured correctly.

4. Start an Android emulator or connect a physical device:
   ```bash
   flutter devices
   ```
   Then select a target device or emulator.

5. Run the app locally:
   ```bash
   flutter run
   ```
   If you want to target a specific device:
   ```bash
   flutter run -d <device-id>
   ```

6. Allow location permissions when prompted:
   BikeNav requires access to GPS/location services for route planning and live navigation.

## Building an Android APK

```bash
flutter build apk
```

The APK is generated at:

```text
build/app/outputs/flutter-apk/app-release.apk
```

## Current Project Notes

- Accounts, bike profiles, and community paths are stored locally using SharedPreferences.
- The backend code is not currently connected to the app; community paths do not sync across devices.
- The MTA timetable uses published schedule data, not real-time train arrivals or service alerts.
- Place search uses Photon, and bicycle routes are requested from Valhalla.
- The map uses OpenStreetMap-based map tiles. Follow the tile provider's usage policy when deploying the app to more users.

## Releases

Android users can install a published APK from the repository's Releases page when a release is available.

## License

This project does not currently have a specific license.
