# Builds the BikeNav backend into a small native image. Render builds this
# from the `backend` folder (Root Directory: backend).
FROM dart:stable AS build

WORKDIR /app
COPY pubspec.* ./
RUN dart pub get

COPY . .
RUN dart pub get --offline
RUN dart compile exe bin/server.dart -o bin/server

# /runtime holds the few system files a compiled Dart program needs,
# including the root certificates used to fetch Supabase's signing keys.
FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/bin/server /app/bin/server

# Render sets PORT; 8080 is only the fallback.
EXPOSE 8080
CMD ["/app/bin/server"]
