# 24/7 Observatory — what iOS allows

## Foreground (app open)
* A 1-second clock drives a **300-second countdown** shown on the lock screen, home widget, GPS and Safety Center.
* When it reaches zero the observatory refreshes: voluntary check-in statuses, USGS earthquakes, NASA EONET events, NWS severe alerts, authorized camera availability, NASA GIBS imagery availability, and connection status.
* **Battery protection**: below 20 % (not charging) or in Low Power Mode only lightweight sources refresh; below 10 % refresh is postponed 15 min.
* **Thermal management**: *serious* thermal state → lightweight refresh; *critical* → postponed 15 min.
* **Offline mode**: network sources are skipped and cached data stays on screen with a freshness indicator (Fresh / Aging / Stale / Never).
* **Automatic reconnection**: cameras reconnect with exponential back-off (2 s → 120 s, up to 8 attempts) and then show *Camera unavailable*.

## Background (app closed)
iOS **cannot guarantee** uninterrupted five-minute background execution. EARTHWATCH submits a `BGAppRefreshTask` with an earliest start of five minutes, but iOS chooses when (often hours apart) or whether it runs — never after a force-quit, rarely in Low Power Mode.

The refresh log records **only refreshes that actually ran**, with their real outcome (*Succeeded*, *Partial*, *Failed*, *Skipped*). The "last successful refresh" timestamp moves only after real data was fetched. Nothing is reported as refreshed when it was not. This behaviour is covered by unit tests (`ObservatoryTests.testCountdownAndHonestLogging`, `AppModelTests.testRefreshIsLoggedHonestlyWhenOffline`).

## Optional privately hosted always-on server
For true 24/7 monitoring, run a small server you own (a home PC, Raspberry Pi or NAS) that polls the same public feeds every five minutes and sends you local-network or self-hosted notifications. CompreFace (Apache-2.0, Docker) can run on that same private server if you want server-side face processing for **your own consented check-in station only** — never a third-party data center. This server is not part of the IPA and is not required.
