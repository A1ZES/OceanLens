# OceanLens

A small command-line tool that gives you the fishing conditions for a spot: waves, swell, wind, water temperature, tide and moon.

```
$ oceanlens 38.48 -8.89 --pretty
OceanLens  38.4800, -8.8900  (Europe/Lisbon)  2026-11-28T22:00+00:00

  Waves     0.8 m  10.8 s  from WNW
  Swell     0.74 m  9.3 s  from WNW
  Wind      2.9 km/h, gusts 4.7  from N
  Water     17 °C     Air 13.1 °C
  Pressure  1024.6 hPa    Cloud 53 %   Rain 0 mm
  Tide*     high 05:08 (0.86 m)   low 22:47 (-1.49 m)
  Sun       rise 07:31  set 17:14
  Moon      waning gibbous, 75% lit   rise 21:32  set 11:31
  Solunar   major 02:59-04:59, 15:28-17:28   minor 11:01-12:01, 21:02-22:02

  * tide is an estimate from modelled sea level, not for navigation
```

<!-- demo GIF: record with `vhs docs/demo.tape`, then uncomment
![demo](docs/demo.gif)
-->

## Why

I fish a lot, mostly around Setúbal, and I'm building an app around it. This is the first piece: it gets all the conditions for one spot in one go. I also wanted an excuse to learn Zig.

Weather and sea data come from [Open-Meteo](https://open-meteo.com/). The moon times are calculated locally, no API.

## Build

Needs [Zig 0.17.1](https://ziglang.org/download/).

```
zig build -Doptimize=ReleaseSmall
./zig-out/bin/oceanlens 38.48 -8.89
```

## Usage

```
oceanlens <lat> <lon> [--pretty] [--days N] [--hourly]
oceanlens [--serve]
```

It prints JSON by default. `--pretty` prints the table above, and `--days N` adds a forecast for the next N days (up to 16). With `--pretty`, `--hourly` adds an hour-by-hour table for each day.

If the spot is inland or something goes wrong, it exits with an error and prints nothing to stdout.

`--serve`, or no arguments at all (e.g. double-clicking the exe), opens a map in your browser instead: click a spot and its conditions show up below the map. It only listens on your own machine; stop it with Ctrl+C.

## How it works

- Weather and sea forecasts are fetched from Open-Meteo, both requests at once.
- High and low tides are the peaks and dips in the hourly sea-level forecast.
- Moon phase, rise, set and solunar periods are calculated locally with the formulas from Jean Meeus' *Astronomical Algorithms*.

## Does it match reality?

Tide times for Setúbal on 28 Nov 2026, compared with the official [Instituto Hidrográfico](https://www.hidrografico.pt/) table:

| | Official | OceanLens |
|---|---|---|
| High | 04:21 | 04:11 |
| Low | 10:35 | 10:34 |
| High | 16:51 | 16:46 |
| Low | 22:47 | 22:47 |

Moon rise, set and transit match [timeanddate.com](https://www.timeanddate.com/moon/portugal/setubal) to the minute. The tide still comes from a model, so don't use it for navigation.

## License

[Apache 2.0](LICENSE)
