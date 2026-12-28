"""Writes test/alert_fixtures.json: WeatherAndAlerts bytes from the protobuf
code generated from meshtastic/weather_and_alerts.proto (protobufs PR #1245),
for checking the hand-written encoder in src/alerts.mjs.

Usage: python make_alert_fixtures.py <dir with generated meshtastic/weather_and_alerts_pb2.py> > alert_fixtures.json
"""
import json
import math
import sys

sys.path.insert(0, sys.argv[1])
from meshtastic import weather_and_alerts_pb2 as pb  # noqa: E402

A = pb.PublicAlert


def deltas(polygon, decimals):
    scale = 10 ** decimals
    lat, lon, py, px = [], [], 0, 0
    for la, lo in polygon:
        y, x = math.floor(la * scale + 0.5), math.floor(lo * scale + 0.5)  # as JavaScript's Math.round
        lat.append(y - py)
        lon.append(x - px)
        py, px = y, x
    return lat, lon


cases = []

full = dict(alertId=0xDC4AA5DB, revision=1798388400, status=1, eventCode="TOR", eventScheme="SAME", severity=1,
            issued=1798387200, expiresAfter=2700, areaSource=1, decimals=2,
            polygon=[[34.61, -98.4], [34.75, -98.21], [34.52, -98.05], [34.41, -98.33]],
            regionScheme="SAME", regionCodes=["040031", "040051"], areaDescription="Comanche; Grady, OK",
            eventText="", language="en", urgency=1, certainty=1, source="NWS OUN", textId=0x8E1D127A, idSource=1)
lat, lon = deltas(full["polygon"], 2)
cases.append(("full alert", full, pb.WeatherAndAlerts(alert=A(
    alert_id=full["alertId"], revision=full["revision"], status=1, event_code="TOR", event_scheme="SAME", severity=1,
    issued=full["issued"], expires_after=2700, area_source=1, decimals=2, lat=lat, lon=lon,
    region_scheme="SAME", region_codes=full["regionCodes"], area_description=full["areaDescription"],
    language="en", urgency=1, certainty=1, source="NWS OUN", text_id=full["textId"], id_source=1))))

cancel = dict(alertId=0x1234ABCD, revision=1798390000, status=3, cancelled=True, eventCode="SVR", eventScheme="SAME",
              issued=1798387200, source="TEST")
cases.append(("cancelled test alert", cancel, pb.WeatherAndAlerts(alert=A(
    alert_id=cancel["alertId"], revision=cancel["revision"], status=3, cancelled=True, event_code="SVR",
    event_scheme="SAME", issued=cancel["issued"], source="TEST"))))

south = dict(alertId=7, revision=1, status=1, eventCode="Bushfire", eventScheme="AU-EW", eventText="Bush Fire",
             issued=1798387200, areaSource=2, decimals=7, polygon=[[-33.8688197, 151.2092955], [-33.9, 151.3], [-34.0, 151.1]])
lat, lon = deltas(south["polygon"], 7)
cases.append(("southern hemisphere, full precision, approximate", south, pb.WeatherAndAlerts(alert=A(
    alert_id=7, revision=1, status=1, event_code="Bushfire", event_scheme="AU-EW", event_text="Bush Fire",
    issued=south["issued"], area_source=2, decimals=7, lat=lat, lon=lon))))

hazards = dict(alertId=0x95AEF61C, revision=1798388400, status=1, eventCode="SVR", eventScheme="SAME", severity=2,
               issued=1798387200, expiresAfter=2700, areaSource=1, decimals=2,
               polygon=[[34.3, -98.55], [34.42, -98.45], [34.36, -98.25]], language="en", source="NWS OUN",
               maxWindGustKmh=97, maxHailSizeMm=25, tornadoDetection=2, damageThreat=1,
               text="For your protection move to an interior room on the lowest floor of a building.")
lat, lon = deltas(hazards["polygon"], 2)
cases.append(("hazards and text", hazards, pb.WeatherAndAlerts(alert=A(
    alert_id=hazards["alertId"], revision=hazards["revision"], status=1, event_code="SVR", event_scheme="SAME", severity=2,
    issued=hazards["issued"], expires_after=2700, area_source=1, decimals=2, lat=lat, lon=lon, language="en", source="NWS OUN",
    max_wind_gust_kmh=97, max_hail_size_mm=25, tornado_detection=2, damage_threat=1, text=hazards["text"]))))

layers = []
radar = dict(observed=1798388100, staleAfter=1800, alertIds=[0xDC4AA5DB, 0x00000001],
             area={"northI": 349500000, "westI": -988500000, "eastI": -979500000}, im4=list(range(120)), source="NEXRAD")
layers.append(("radar layer", radar, pb.WeatherAndAlerts(layer=pb.MapLayer(
    observed=radar["observed"], stale_after=1800, alert_ids=radar["alertIds"], north_i=349500000, west_i=-988500000,
    east_i=-979500000, im4=bytes(range(120)), source="NEXRAD"))))
clear = dict(observed=1798389000, area={"northI": 349500000, "westI": -988500000, "eastI": -979500000})
layers.append(("empty layer, clears", clear, pb.WeatherAndAlerts(layer=pb.MapLayer(
    observed=clear["observed"], north_i=349500000, west_i=-988500000, east_i=-979500000))))

json.dump({
    "alerts": [{"name": n, "input": i, "hex": m.SerializeToString().hex()} for n, i, m in cases],
    "layers": [{"name": n, "input": i, "hex": m.SerializeToString().hex()} for n, i, m in layers],
}, sys.stdout, indent=1)
