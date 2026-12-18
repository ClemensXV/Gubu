#!/usr/bin/env python3
"""Builds a folder of made-up sample files for screenshots of Gubu.

Everything in it is generated here: no personal files, no third-party
images. It shows off the previews (Markdown, code, CSV, JSON, XML, images,
PDF, 3D model, archives), Compare Files, Git status letters and folder
sizes.

Usage: Scripts/make-demo-folder.py [target]   (default: /Users/Shared/Gubu Demo)
The target is deleted and built again on each run.
"""
import math
import os
import random
import shutil
import struct
import subprocess
import sys
import tarfile
import zipfile
import zlib

TARGET = sys.argv[1] if len(sys.argv) > 1 else "/Users/Shared/Gubu Demo"
random.seed(7)


def write(rel, text):
    path = os.path.join(TARGET, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text.lstrip("\n"))
    return path


# ---------------------------------------------------------------- images

def png(path, w, h, pixel):
    rows = []
    for y in range(h):
        row = bytearray(b"\x00")
        for x in range(w):
            row += bytes(pixel(x, y))
        rows.append(bytes(row))
    raw = b"".join(rows)

    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    data = (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 6))
            + chunk(b"IEND", b""))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def mix(a, b, t):
    t = max(0.0, min(1.0, t))
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def landscape(path, sky_top, sky_bottom, sun, layers, w=1200, h=800, seed=0):
    """A sky gradient, a sun and a few mountain ridges in front of each other."""
    rnd = random.Random(seed)
    ridges = []
    for i, color in enumerate(layers):
        base = h * (0.45 + 0.13 * i)
        waves = [(rnd.uniform(0.002, 0.012), rnd.uniform(0, 6.28), rnd.uniform(15, 70)) for _ in range(4)]
        heights = [base - sum(a * math.sin(f * x + p) for f, p, a in waves) for x in range(w)]
        ridges.append((heights, color))
    sx, sy, sr = w * 0.68, h * 0.38, h * 0.09

    def pixel(x, y):
        for heights, color in reversed(ridges):
            if y >= heights[x]:
                return color
        d = math.hypot(x - sx, y - sy)
        if d < sr:
            return sun
        sky = mix(sky_top, sky_bottom, y / (h * 0.75))
        glow = max(0.0, 1 - d / (sr * 4))
        return mix(sky, sun, glow * 0.55)

    png(path, w, h, pixel)


def make_photos():
    sets = [
        ("Sunset over the Ridge.png", (32, 40, 92), (247, 152, 92), (255, 228, 170),
         [(92, 54, 84), (60, 36, 66), (34, 22, 44)]),
        ("Blue Hour.png", (12, 24, 60), (82, 120, 180), (230, 240, 255),
         [(40, 62, 104), (26, 42, 78), (14, 24, 50)]),
        ("Morning Fog.png", (170, 196, 214), (236, 232, 222), (255, 250, 236),
         [(150, 170, 178), (112, 136, 146), (78, 100, 112)]),
        ("Desert Evening.png", (70, 52, 110), (250, 186, 110), (255, 240, 200),
         [(190, 110, 70), (150, 80, 56), (100, 52, 44)]),
        ("Northern Lake.png", (20, 60, 70), (140, 210, 200), (240, 255, 245),
         [(40, 96, 90), (24, 70, 66), (12, 44, 44)]),
        ("Autumn Hills.png", (96, 140, 196), (250, 214, 160), (255, 245, 210),
         [(196, 120, 50), (150, 80, 36), (96, 50, 28)]),
    ]
    for i, (name, top, bottom, sun, layers) in enumerate(sets):
        landscape(os.path.join(TARGET, "Photos", name), top, bottom, sun, layers, seed=i + 1)


# ---------------------------------------------------------------- 3D model

def make_stl(path, R=30.0, r=10.0, nu=64, nv=32):
    """A torus as binary STL, sizes in millimetres."""
    def p(u, v):
        return ((R + r * math.cos(v)) * math.cos(u), (R + r * math.cos(v)) * math.sin(u), r * math.sin(v) + r)

    tris = []
    for i in range(nu):
        for j in range(nv):
            u0, u1 = 2 * math.pi * i / nu, 2 * math.pi * (i + 1) / nu
            v0, v1 = 2 * math.pi * j / nv, 2 * math.pi * (j + 1) / nv
            a, b, c, d = p(u0, v0), p(u1, v0), p(u1, v1), p(u0, v1)
            tris += [(a, b, c), (a, c, d)]
    out = bytearray(b"Gubu demo torus".ljust(80, b" ") + struct.pack("<I", len(tris)))
    for a, b, c in tris:
        ux, uy, uz = (b[k] - a[k] for k in range(3))
        vx, vy, vz = (c[k] - a[k] for k in range(3))
        n = (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)
        ln = math.sqrt(sum(k * k for k in n)) or 1
        out += struct.pack("<3f", *(k / ln for k in n))
        for v in (a, b, c):
            out += struct.pack("<3f", *v)
        out += b"\x00\x00"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(out)


# ---------------------------------------------------------------- PDF

def make_pdf(path, pages):
    """A small text-only PDF, one list of lines per page."""
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", None,
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>"]
    kids = []
    for lines in pages:
        ops = ["BT", "/F2 22 Tf", "60 770 Td", f"({lines[0]}) Tj", "/F1 12 Tf", "0 -36 Td"]
        for line in lines[1:]:
            ops += [f"({line}) Tj", "0 -20 Td"]
        ops.append("ET")
        stream = "\n".join(ops)
        objs.append(f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream")
        content = len(objs)
        objs.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
                    f"/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents {content} 0 R >>")
        kids.append(f"{len(objs)} 0 R")
    objs[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {len(kids)} >>"
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, o in enumerate(objs, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n{o}\nendobj\n".encode("latin-1")
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(out)


# ---------------------------------------------------------------- project

PROJECT_FILES = {
    "README.md": """
# Aurora

A tiny weather station that logs **temperature**, **humidity** and
**pressure** every minute and draws them as a chart.

## Features

- Reads a BME280 sensor over I²C
- Keeps 30 days of readings in a SQLite file
- Serves a small dashboard on port `8080`

## Getting started

```bash
swift build -c release
.build/release/aurora --port 8080
```

| Reading     | Unit | Interval |
|-------------|------|----------|
| Temperature | °C   | 60 s     |
| Humidity    | %    | 60 s     |
| Pressure    | hPa  | 60 s     |

> Aurora is a made-up sample project for the Gubu screenshots.
""",
    "Package.swift": """
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Aurora",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Aurora", path: "Sources/Aurora"),
        .testTarget(name: "AuroraTests", dependencies: ["Aurora"]),
    ]
)
""",
    "Sources/Aurora/main.swift": """
import Foundation

let station = Station(sensor: BME280(bus: 1))
let server = Dashboard(port: 8080, station: station)

station.start(every: .seconds(60))
server.run()
""",
    "Sources/Aurora/Station.swift": """
import Foundation

/// Reads the sensor on a timer and keeps the readings.
final class Station {
    struct Reading: Codable {
        let date: Date
        let temperature: Double
        let humidity: Double
        let pressure: Double
    }

    private let sensor: BME280
    private(set) var readings: [Reading] = []

    init(sensor: BME280) {
        self.sensor = sensor
    }

    func start(every interval: Duration) {
        Task {
            while true {
                readings.append(sensor.read())
                try await Task.sleep(for: interval)
            }
        }
    }

    var average: Double {
        guard !readings.isEmpty else { return 0 }
        return readings.map(\\.temperature).reduce(0, +) / Double(readings.count)
    }
}
""",
    "Sources/Aurora/BME280.swift": """
import Foundation

struct BME280 {
    let bus: Int

    func read() -> Station.Reading {
        Station.Reading(date: .now, temperature: 21.4, humidity: 48, pressure: 1013.2)
    }
}
""",
    "Sources/Aurora/Dashboard.swift": """
import Foundation

struct Dashboard {
    let port: Int
    let station: Station

    func run() {
        print("Dashboard on http://localhost:\\(port)")
        RunLoop.main.run()
    }
}
""",
    "Tests/AuroraTests/StationTests.swift": """
import XCTest
@testable import Aurora

final class StationTests: XCTestCase {
    func testAverageOfNoReadingsIsZero() {
        XCTAssertEqual(Station(sensor: BME280(bus: 1)).average, 0)
    }
}
""",
    ".gitignore": ".build/\n*.sqlite\n",
    "LICENSE": "MIT License\n\nCopyright (c) 2026 Aurora contributors\n",
}


def git(*args):
    env = dict(os.environ,
               GIT_AUTHOR_NAME="Aurora Demo", GIT_AUTHOR_EMAIL="demo@example.com",
               GIT_COMMITTER_NAME="Aurora Demo", GIT_COMMITTER_EMAIL="demo@example.com",
               GIT_AUTHOR_DATE="2026-11-02T10:00:00", GIT_COMMITTER_DATE="2026-11-02T10:00:00")
    subprocess.run(["git", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false", *args],
                   cwd=os.path.join(TARGET, "Aurora"), env=env, check=True, capture_output=True)


def make_project():
    for rel, text in PROJECT_FILES.items():
        write(os.path.join("Aurora", rel), text)
    git("init")
    git("add", "-A")
    git("commit", "-m", "First version of the station")
    # Changes for the status letters: M (modified), A (staged), ? (untracked).
    with open(os.path.join(TARGET, "Aurora/Sources/Aurora/Station.swift"), "a") as f:
        f.write("\nextension Station {\n    var latest: Reading? { readings.last }\n}\n")
    write("Aurora/Sources/Aurora/Chart.swift",
          "import Foundation\n\n/// Draws the readings as an SVG line chart.\nstruct Chart {\n    let readings: [Station.Reading]\n}\n")
    git("add", "Sources/Aurora/Chart.swift")
    write("Aurora/notes.txt", "Try a second sensor on the balcony.\n")


# ---------------------------------------------------------------- the rest

def make_data():
    months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    lines = ["Month;Region;Units;Revenue (EUR);Growth"]
    for i, m in enumerate(months):
        for region in ("North", "South"):
            units = 800 + i * 55 + random.randint(-60, 90) + (120 if region == "North" else 0)
            lines.append(f"{m} 2026;{region};{units};{units * 24.9:.2f};{random.uniform(-3, 9):.1f} %")
    write("Data/sales-2026.csv", "\n".join(lines) + "\n")
    write("Data/station.json", """
{
  "name": "Aurora",
  "location": { "latitude": 47.37, "longitude": 8.54, "altitude": 408 },
  "sensors": [
    { "id": "bme280", "bus": 1, "interval": 60, "enabled": true },
    { "id": "rain", "pin": 17, "interval": 300, "enabled": false }
  ],
  "dashboard": { "port": 8080, "theme": "dark", "days": 30 }
}
""")
    write("Data/feed.xml", """
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>Aurora readings</title>
    <item><title>21.4 °C, 48 %</title><pubDate>Mon, 02 Nov 2026 10:00:00 GMT</pubDate></item>
    <item><title>20.9 °C, 51 %</title><pubDate>Mon, 02 Nov 2026 09:00:00 GMT</pubDate></item>
  </channel>
</rss>
""")
    # Some weight for the folder sizes and the treemap: files of many sizes
    # in a few folders, so the map shows more than one block.
    rnd = random.Random(11)
    folders = {
        "Raw/2025": [(f"readings-2025-{m:02d}.bin", rnd.uniform(0.6, 3.2)) for m in range(1, 13)],
        "Raw/2026": [(f"readings-2026-{m:02d}.bin", rnd.uniform(0.6, 3.2)) for m in range(1, 12)],
        "Backups": [("station-2024.db", 9.5), ("station-2025.db", 14.0), ("dashboard.tar", 4.2)],
        "Exports": [(f"export-{q}.csv", rnd.uniform(0.3, 1.6)) for q in ("Q1", "Q2", "Q3", "Q4")],
        "Charts": [(f"chart-{m}.svg", rnd.uniform(0.1, 0.5)) for m in ("temp", "humidity", "pressure", "rain")],
    }
    for folder, files in folders.items():
        for name, mb in files:
            path = os.path.join(TARGET, "Data", folder, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(os.urandom(int(mb * 1024 * 1024)))


def make_compare():
    base = """
# Aurora settings
station:
  name: Aurora
  interval: 60
  units: metric
sensors:
  - id: bme280
    bus: 1
dashboard:
  port: 8080
  theme: light
  days: 14
logging:
  level: info
"""
    write("Compare/settings-old.yaml", base)
    write("Compare/settings-new.yaml", base
          .replace("interval: 60", "interval: 30")
          .replace("theme: light", "theme: dark")
          .replace("days: 14", "days: 30")
          .replace("    bus: 1\n", "    bus: 1\n  - id: rain\n    pin: 17\n")
          .replace("level: info", "level: debug"))


def make_documents():
    write("Documents/Notes.md", """
# Ideas

1. Put a second sensor on the balcony
2. Send a push message below 0 °C
3. Export a month as CSV
""")
    write("Documents/todo.txt", "- order a spare sensor\n- check the battery\n- clean the rain gauge\n")
    make_pdf(os.path.join(TARGET, "Documents/Station Report.pdf"), [
        ["Aurora - November report", "Average temperature: 8.6 C", "Lowest: -1.2 C on 21 November",
         "Highest: 14.9 C on 3 November", "Rain on 12 of 30 days", "", "All readings were taken every 60 seconds."],
        ["Notes", "The sensor was cleaned on 15 November.", "No readings were lost this month."],
    ])


def make_archives():
    os.makedirs(os.path.join(TARGET, "Archives"), exist_ok=True)
    src = os.path.join(TARGET, "Aurora")
    with zipfile.ZipFile(os.path.join(TARGET, "Archives/Aurora-1.0.zip"), "w", zipfile.ZIP_DEFLATED) as z:
        for root, dirs, files in os.walk(src):
            dirs[:] = [d for d in dirs if d != ".git"]
            for name in files:
                full = os.path.join(root, name)
                z.write(full, os.path.join("Aurora-1.0", os.path.relpath(full, src)))
    with tarfile.open(os.path.join(TARGET, "Archives/photos-backup.tar.gz"), "w:gz") as t:
        t.add(os.path.join(TARGET, "Photos"), arcname="Photos")


def main():
    if os.path.exists(TARGET):
        shutil.rmtree(TARGET)
    os.makedirs(TARGET)
    make_project()
    make_photos()
    make_stl(os.path.join(TARGET, "3D/Ring.stl"))
    make_data()
    make_compare()
    make_documents()
    make_archives()
    print(TARGET)


if __name__ == "__main__":
    main()
