#include <Arduino.h>
#include <Wire.h>
#include <driver/gpio.h>
#include <Adafruit_FXOS8700.h>
#include <Adafruit_Sensor.h>

// ============================================================
// Minimal FXOS8700 + Hall logger
// Purpose: capture raw sensor data so we can characterize the
// FXOS8700 magnetometer scale/offset/noise and tune the
// translation estimator for it.
//
// FXOS8700 is on Wire1 (SDA=GPIO6, SCL=GPIO9)
// Hall sensor is on GPIO5
// ============================================================

static constexpr int HALL_PIN     = 5;
static constexpr int WIRE1_SDA    = 6;
static constexpr int WIRE1_SCL    = 9;
static constexpr uint32_t SERIAL_BAUD = 921600;

// FXOS8700 can do magnetometer at 400 Hz in hybrid mode (accel+mag)
// or standalone. We use hybrid so we get accel too.
Adafruit_FXOS8700 fxos = Adafruit_FXOS8700(0x8700A, 0x8700B);

// Hall ring buffer
struct HallEvent { uint32_t t_us; uint32_t edge_total; uint8_t level; };
static constexpr uint16_t HALL_BUF_SIZE = 256;
volatile HallEvent g_hall_buf[HALL_BUF_SIZE];
volatile uint16_t  g_hall_head = 0;
volatile uint16_t  g_hall_tail = 0;
volatile uint32_t  g_hall_edge_total = 0;
volatile uint8_t   g_hall_last_level = HIGH;

static uint32_t g_seq = 0;

void IRAM_ATTR hallIsr() {
  const uint8_t level = (uint8_t)gpio_get_level((gpio_num_t)HALL_PIN);
  if (level == g_hall_last_level) return;
  g_hall_last_level = level;
  g_hall_edge_total++;

  const uint16_t next = (uint16_t)((g_hall_head + 1U) % HALL_BUF_SIZE);
  if (next == g_hall_tail) return; // overflow, drop
  g_hall_buf[g_hall_head].t_us = micros();
  g_hall_buf[g_hall_head].edge_total = g_hall_edge_total;
  g_hall_buf[g_hall_head].level = level;
  g_hall_head = next;
}

static void printHeader() {
  Serial.println(F("# FXOS8700 sensor logger"));
  Serial.println(
    F("seq,event,t_us,hall_edge_total,hall_level,"
      "mag_x,mag_y,mag_z,"
      "accel_x,accel_y,accel_z")
  );
}

void setup() {
  Serial.begin(SERIAL_BAUD);
  unsigned long t0 = millis();
  while (!Serial && (millis() - t0) < 3000UL) delay(10);
  delay(200);

  // Hall sensor
  pinMode(HALL_PIN, INPUT_PULLUP);
  g_hall_last_level = (uint8_t)gpio_get_level((gpio_num_t)HALL_PIN);
  attachInterrupt(digitalPinToInterrupt(HALL_PIN), hallIsr, CHANGE);

  // FXOS8700 on Wire1
  Wire1.begin(WIRE1_SDA, WIRE1_SCL);
  Wire1.setClock(400000);

  // 1. changed FXOS8700_ADDRESS to 0x1F
  if (!fxos.begin(0x1F, &Wire1)) {
    Serial.println(F("# ERROR: FXOS8700 not found on Wire1"));
    while (1) delay(1000);
  }

  // 2. changed FXOS8700_RANGE_2G to ACCEL_RANGE_2G
  fxos.setAccelRange(ACCEL_RANGE_2G);

  // 3. changed FXOS8700_HYBRID to HYBRID_MODE
  fxos.setSensorMode(HYBRID_MODE);

  // 4. changed FXOS8700_ODR_400HZ to ODR_400HZ
  fxos.setOutputDataRate(ODR_400HZ);

  Serial.println(F("# FXOS8700 initialized on Wire1 (400 Hz hybrid)"));
  printHeader();
}

void loop() {
  // Read FXOS8700 as fast as possible
  sensors_event_t accel_event, mag_event;
  if (fxos.getEvent(&accel_event, &mag_event)) {
    uint32_t now_us = micros();
    uint32_t hall_snap;
    uint8_t hall_level_snap;
    noInterrupts();
    hall_snap = g_hall_edge_total;
    hall_level_snap = g_hall_last_level;
    interrupts();

    // Magnetometer values are in micro-Tesla (uT)
    // Accelerometer values are in m/s^2
    Serial.printf(
      "%lu,FXOS,%lu,%lu,%u,%.4f,%.4f,%.4f,%.6f,%.6f,%.6f\n",
      (unsigned long)g_seq++,
      (unsigned long)now_us,
      (unsigned long)hall_snap,
      (unsigned int)hall_level_snap,
      mag_event.magnetic.x,
      mag_event.magnetic.y,
      mag_event.magnetic.z,
      accel_event.acceleration.x,
      accel_event.acceleration.y,
      accel_event.acceleration.z
    );
  }

  // Drain hall events
  while (true) {
    HallEvent evt{};
    bool have = false;
    noInterrupts();
    if (g_hall_tail != g_hall_head) {
      evt = *(HallEvent*)&g_hall_buf[g_hall_tail];
      g_hall_tail = (uint16_t)((g_hall_tail + 1U) % HALL_BUF_SIZE);
      have = true;
    }
    interrupts();
    if (!have) break;

    Serial.printf(
      "%lu,HALL,%lu,%lu,%u,0,0,0,0,0,0\n",
      (unsigned long)g_seq++,
      (unsigned long)evt.t_us,
      (unsigned long)evt.edge_total,
      (unsigned int)evt.level
    );
  }
}