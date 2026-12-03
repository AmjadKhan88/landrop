#!/usr/bin/env bash
set -euo pipefail

echo "1. Ensuring Android Gradle wrapper files exist..."
if [ ! -f "android/gradlew" ]; then
  MANIFEST_BACKUP=""
  if [ -f "android/app/src/main/AndroidManifest.xml" ]; then
    MANIFEST_BACKUP=$(mktemp)
    cp android/app/src/main/AndroidManifest.xml "$MANIFEST_BACKUP"
  fi
  flutter create --platforms=android --project-name=landrop .
  if [ -n "$MANIFEST_BACKUP" ]; then
    cp "$MANIFEST_BACKUP" android/app/src/main/AndroidManifest.xml
    rm -f "$MANIFEST_BACKUP"
  fi
fi

echo "2. Fetching Flutter packages..."
flutter pub get

echo "3. Running Dart static analyzer..."
flutter analyze

echo "4. Building Android Release APK..."
flutter build apk --release

echo ""
echo "Build complete!"
echo "APK location: build/app/outputs/flutter-apk/app-release.apk"
