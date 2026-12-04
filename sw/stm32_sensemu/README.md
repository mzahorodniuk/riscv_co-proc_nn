# stm32_sensemu: Nucleo-F446RE as the SoC's sensor

The Nucleo plays the 3-axis accelerometer of the sensor contract
(LSM6DSO layout, int16 Q2.14, 208 Hz, latched DRDY) on Pmod JB. It replays the rides of `~/maintenance_prediction`, which the
PC streams to it over the ST-LINK virtual COM port. No RTL is involved: the
SoC's AXI Quad SPI and the DRDY interrupt (PLIC 7) on JB are already in the
`SENS_JB=1` bitstream.

```
PC sensor_emu_stream.py --VCP--> Nucleo (ring, 208 Hz) --SPI + DRDY, Pmod JB--> SoC ae_sensor --UART--> per-ride report
```

## Wiring (GND only, no 3V3: each board on its own USB)

| Signal | Pmod JB | Nucleo   | STM32 |
|--------|---------|----------|-------|
| CS_n   | JB1     | A2 (CN8) | PA4 SPI1_NSS + EXTI4 |
| MOSI   | JB2     | D4 (CN9) | PB5 SPI1_MOSI |
| MISO   | JB3     | D5 (CN9) | PB4 SPI1_MISO |
| SCLK   | JB4     | D3 (CN9) | PB3 SPI1_SCK |
| DRDY   | JB7     | D7 (CN9) | PA8 |
| GND    | JB5     | GND      | |

Flash the Nucleo before wiring: PB3/PB4 are JTAG pins after reset.

## Run

```sh
# 1. Nucleo (once)
cd sw/stm32_sensemu && pio run -t upload

# 2. SoC: SENS_JB=1 bitstream with an RM that has the feature ops (RM Q), then
make -C sw/SoC/examples/ae_sensor            # HOP=104 RIDES=20 HEALTHY_RIDES=10
sw/host/board_jtag.sh run sw/SoC/examples/ae_sensor/bin/ae_sensor.elf uart.log 1500
#    -> "sensor: WHO_AM_I 0x6c", "waiting for the stream"

# 3. PC, while ae_sensor waits (~19 min for all 20 rides)
python3 sw/host/sensor_emu_stream.py                       # fhi:1-10,break:1-10
python3 sw/host/sensor_emu_stream.py --rides fhi:1-2,break:1-2   # with RIDES=4 HEALTHY_RIDES=2
```

The SoC prints one `Average window error` per ride and finishes with
`healthy max …, faulty min …`, `rides separated` and `RESULT: PASS`. The
streamer prints the Nucleo's view of each ride. `ok` means every sample was read
exactly once by the FPGA, with no overruns and no underruns.

## Protocol (VCP, 115200 8N1)

- Nucleo → PC: `READY <ring> <credit> <odr>` while idle, every 500 ms;
  `C` (<credit> more samples allowed); `S <ride> <samples> <reads> <overruns> <underruns>`.
- PC → Nucleo: raw samples, 6 bytes `x y z` int16 LE. The sample
  `(0x8000, 0x8000, 0x8000)` ends a ride, and DRDY then pauses `GAP_MS` (1 s).
  The SoC closes a ride after 300 ms without DRDY.
- `ODR_HZ`, `GAP_MS` and `UART_BAUD` are build flags in `platformio.ini`.
