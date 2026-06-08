#include <Arduino.h>
#include <Wire.h>
#include <WiFi.h>
#include <WebServer.h>
#include <ESPmDNS.h>
#include <SPI.h>
#include <driver/gpio.h>

#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#include <Adafruit_LC709203F.h>
#include <Adafruit_ADS1X15.h>
#include <Adafruit_FXOS8700.h>
#include <Adafruit_Sensor.h>

// ============================
// User config
// ============================
static const char* WIFI_SSID = "ssid";
static const char* WIFI_PASS = "password";

// Fallback AP if WiFi SSID is blank OR connection fails
static const char* AP_SSID   = "FeatherGenMon";
static const char* AP_PASS   = "feather1234";

// ADS1115 address
static constexpr uint8_t ADS_ADDR = 0x48;

// I2C speeds
static constexpr uint32_t I2C_SLOW_HZ = 100000;   // LC709203F safe
static constexpr uint32_t I2C_FAST_HZ = 400000;   // ADS1115 fast

// Scaling
static constexpr float VGEN_GAIN  = 48.0f;   // Vgen ≈ 48 * Vadc_diff (signed)
static constexpr float VRECT_GAIN = 23.0f;   // Vrect ≈ 23 * V(AIN2)

// Hall scaling
static constexpr float HALL_METERS_PER_EDGE = 0.03f;
static constexpr uint32_t HALL_IDLE_TIMEOUT_MIN_US = 300000;
static constexpr uint32_t HALL_IDLE_TIMEOUT_MULTIPLIER = 2;

// Defaults (editable via Web UI)
static constexpr float DEFAULT_R_LOAD_OHM  = 10.0f;
static constexpr float DEFAULT_R_SHUNT_OHM = 0.2f;

// Sampling / timing
static constexpr uint32_t BAT_SAMPLE_MS   = 15000;
static constexpr uint32_t RMS_WINDOW_MS   = 500;
static constexpr uint32_t URL_PRINT_MS    = 15000;
static constexpr uint32_t TFT_REFRESH_MS  = 50;

// Logging heartbeat timeout from browser -> device
static constexpr uint32_t LOGGING_ACTIVE_TIMEOUT_MS = 2500;

// Pin assignments
static constexpr int HALL_PIN = 5;   // board D5 header pin = GPIO5

// FXOS8700 on Wire1
static constexpr int     WIRE1_SDA   = 6;   // GPIO6 = D6
static constexpr int     WIRE1_SCL   = 9;   // GPIO9 = D9
static constexpr uint8_t FXOS_ADDR   = 0x1F;

// ============================
// Translation model (FXOS8700 magnetometer + Hall fusion)
// ============================
static constexpr float MAG_PERIOD_MM     = 60.0f;
static constexpr float HALL_MM_PER_EDGE  = 30.0f;
static constexpr float MM_PER_RAD        = MAG_PERIOD_MM / (2.0f * PI);
static constexpr int   PHASE_SIGN        = +1;
static constexpr float MAG_X_NOMINAL_ABS = 650.0f;
static constexpr float MAG_Y_NOMINAL_ABS = 400.0f;
static constexpr float EDGE_ARM_MM       = 8.0f;
static constexpr float PHASE_VEL_DIR_ON  = 0.8f;
static constexpr float PHASE_VEL_DIR_OFF = 0.35f;
static constexpr float MAX_SUBEDGE_MM    = 35.0f;
static constexpr float DELTA_OVERRIDE_MM = 20.0f;
static constexpr float MIN_PHASE_RADIUS  = 0.15f;
static constexpr float MIN_CAL_SPAN_X    = 260.0f;
static constexpr float MIN_CAL_SPAN_Y    = 160.0f;
static constexpr float MINMAX_RELAX_RATE = 0.0001f;
static constexpr float PHASE_VEL_ALPHA   = 0.50f;
static constexpr float STATIONARY_VEL_DECAY   = 0.92f;
static constexpr float STATIONARY_ACCEL_THRESH = 0.15f;

// ============================
// Globals
// ============================
WebServer server(80);
Adafruit_LC709203F lc;
Adafruit_ADS1115 ads;
Adafruit_ST7789 tft = Adafruit_ST7789(TFT_CS, TFT_DC, TFT_RST);
static GFXcanvas16 tftCanvas(240, 135);

static bool ads_ok = false;
static bool lc_ok  = false;
static bool tft_ok = false;

// FXOS8700 IMU (on Wire1)
Adafruit_FXOS8700 fxos = Adafruit_FXOS8700(0x8700A, 0x8700B);
static bool fxos_ok = false;

static bool wifi_is_ap = false;
static uint32_t last_url_print_ms = 0;

// Editable values from Web UI
static float g_r_load_ohm  = DEFAULT_R_LOAD_OHM;
static float g_r_shunt_ohm = DEFAULT_R_SHUNT_OHM;

// TFT/logging state
static bool g_tft_user_enabled = true;
static bool g_tft_backlight_on = false;
static bool g_logging_active = false;
static uint32_t g_logging_last_ping_ms = 0;

// Manual mode only
enum class ModeSetting : uint8_t { BYPASS = 0, RECTIFIED = 1 };
static ModeSetting g_mode_setting = ModeSetting::RECTIFIED;

static const char* modeSettingStr(ModeSetting m) {
  switch (m) {
    case ModeSetting::BYPASS:    return "bypass";
    case ModeSetting::RECTIFIED: return "rectified";
    default:                     return "bypass";
  }
}

// ============================
// Experiment state
// ============================
struct ExperimentState {
  bool active = false;
  char run_id[48] = "";
  float amplitude_cmd_m = NAN;
  float period_cmd_s = NAN;
  int repeat_idx = -1;
  uint32_t started_t_ms = 0;
};

static ExperimentState g_exp;

// ============================
// I2C speed state
// ============================
enum class I2CSpeed : uint8_t { SLOW_100K = 0, FAST_400K = 1 };
static I2CSpeed g_i2c_speed = I2CSpeed::SLOW_100K;

static inline void setI2CSlow() {
  if (g_i2c_speed != I2CSpeed::SLOW_100K) {
    Wire.setClock(I2C_SLOW_HZ);
    g_i2c_speed = I2CSpeed::SLOW_100K;
  }
}

static inline void setI2CFast() {
  if (g_i2c_speed != I2CSpeed::FAST_400K) {
    Wire.setClock(I2C_FAST_HZ);
    g_i2c_speed = I2CSpeed::FAST_400K;
  }
}

// ============================
// Hall interrupt state
// ============================
volatile uint32_t g_hall_edge_total = 0;
volatile uint32_t g_hall_edge_since_window = 0;
volatile uint32_t g_hall_last_edge_us = 0;
volatile uint32_t g_hall_last_period_us = 0;
volatile uint8_t  g_hall_last_level = HIGH;

void IRAM_ATTR hallIsr() {
  uint8_t level = (uint8_t)gpio_get_level((gpio_num_t)HALL_PIN);

  if (level == g_hall_last_level) return;

  uint32_t now_us = micros();

  if (g_hall_last_edge_us != 0) {
    g_hall_last_period_us = now_us - g_hall_last_edge_us;
  }
  g_hall_last_edge_us = now_us;

  g_hall_edge_total++;
  g_hall_edge_since_window++;

  g_hall_last_level = level;
}

// ============================
// Translation estimator
// ============================
struct EstimatorState {
  float mag_x_raw = 0.0f, mag_y_raw = 0.0f, mag_z_raw = 0.0f;
  float accel_y_raw = 0.0f, accel_y_grav = 0.0f;
  float accel_y = 0.0f, accel_y_f = 0.0f;

  bool mag_init = false;
  float mag_x_min = 0.0f, mag_x_max = 0.0f;
  float mag_y_min = 0.0f, mag_y_max = 0.0f;
  bool cal_valid = false;
  float mag_x_center = 0.0f, mag_y_center = 0.0f;
  float mag_x_amp = MAG_X_NOMINAL_ABS, mag_y_amp = MAG_Y_NOMINAL_ABS;

  bool phase_init = false;
  float phase_wrapped_prev = 0.0f, phase_unwrapped = 0.0f;
  float phase_vel_filt = 0.0f;
  uint32_t phase_t_us_prev = 0;
  float norm_radius = 0.0f;
  int motion_dir = 0;

  uint32_t hall_raw_processed = 0;
  int32_t hall_signed_edges = 0;
  float hall_anchor_mm = 0.0f, last_accept_pos_mm = 0.0f;
  uint32_t last_accept_ms = 0;
  float phase_origin_mm = 0.0f;
  float position_mm = 0.0f;
};

static EstimatorState est;

static inline float clampf(float x, float lo, float hi) { return x < lo ? lo : (x > hi ? hi : x); }
static inline int signi(float x) { return x > 0 ? 1 : (x < 0 ? -1 : 0); }

static inline float wrapPi(float a) {
  while (a > PI)  a -= 2.0f * PI;
  while (a < -PI) a += 2.0f * PI;
  return a;
}

static float currentPhaseTrackMm() { return (float)PHASE_SIGN * est.phase_unwrapped * MM_PER_RAD; }
static float currentMagAlignedPosMm() { return currentPhaseTrackMm() - est.phase_origin_mm; }

static void zeroPosition() {
  noInterrupts();
  est.hall_raw_processed = g_hall_edge_total;
  interrupts();

  est.hall_signed_edges = 0;
  est.hall_anchor_mm = 0.0f;
  est.last_accept_pos_mm = 0.0f;
  est.last_accept_ms = millis();
  est.phase_origin_mm = currentPhaseTrackMm();
  est.position_mm = 0.0f;
}

static void estUpdateAccel(float ay_raw) {
  est.accel_y_raw = ay_raw;
  if (est.accel_y_grav == 0.0f && fabsf(ay_raw) > 1.0f) est.accel_y_grav = ay_raw;
  est.accel_y_grav += 0.001f * (ay_raw - est.accel_y_grav);
  est.accel_y = ay_raw - est.accel_y_grav;
  est.accel_y_f += 0.18f * (est.accel_y - est.accel_y_f);
}

static void estUpdateMag(float mx, float my, float mz, uint32_t now_us) {
  est.mag_x_raw = mx;
  est.mag_y_raw = my;
  est.mag_z_raw = mz;

  if (!est.mag_init) {
    est.mag_init = true;
    est.mag_x_min = est.mag_x_max = mx;
    est.mag_y_min = est.mag_y_max = my;
  } else {
    if (mx < est.mag_x_min) est.mag_x_min = mx;
    if (mx > est.mag_x_max) est.mag_x_max = mx;
    if (my < est.mag_y_min) est.mag_y_min = my;
    if (my > est.mag_y_max) est.mag_y_max = my;
    est.mag_x_min += MINMAX_RELAX_RATE * (mx - est.mag_x_min);
    est.mag_x_max += MINMAX_RELAX_RATE * (mx - est.mag_x_max);
    est.mag_y_min += MINMAX_RELAX_RATE * (my - est.mag_y_min);
    est.mag_y_max += MINMAX_RELAX_RATE * (my - est.mag_y_max);
  }

  float span_x = est.mag_x_max - est.mag_x_min;
  float span_y = est.mag_y_max - est.mag_y_min;

  if (!est.cal_valid && span_x >= MIN_CAL_SPAN_X && span_y >= MIN_CAL_SPAN_Y) {
    float ncx = (est.mag_x_min + est.mag_x_max) * 0.5f;
    float ncy = (est.mag_y_min + est.mag_y_max) * 0.5f;
    float nax = fmaxf(span_x * 0.5f, 50.0f);
    float nay = fmaxf(span_y * 0.5f, 50.0f);
    float np = atan2f((my - ncy) / nay, (mx - ncx) / nax);
    if (est.phase_init) {
      float pb = currentMagAlignedPosMm();
      float dc = wrapPi(np - est.phase_wrapped_prev);
      est.phase_unwrapped += dc;
      est.phase_wrapped_prev = np;
      est.phase_origin_mm += (currentPhaseTrackMm() - est.phase_origin_mm) - pb;
    }
    est.cal_valid = true;
  }

  if (est.cal_valid) {
    est.mag_x_center = (est.mag_x_min + est.mag_x_max) * 0.5f;
    est.mag_y_center = (est.mag_y_min + est.mag_y_max) * 0.5f;
    est.mag_x_amp = fmaxf(span_x * 0.5f, 50.0f);
    est.mag_y_amp = fmaxf(span_y * 0.5f, 50.0f);
  } else {
    est.mag_x_center = 0.0f;
    est.mag_y_center = 0.0f;
    est.mag_x_amp = MAG_X_NOMINAL_ABS;
    est.mag_y_amp = MAG_Y_NOMINAL_ABS;
  }

  float x_norm = (mx - est.mag_x_center) / est.mag_x_amp;
  float y_norm = (my - est.mag_y_center) / est.mag_y_amp;
  float radius = sqrtf(x_norm * x_norm + y_norm * y_norm);
  est.norm_radius = radius;
  float phase_wrapped = atan2f(y_norm, x_norm);

  if (!est.phase_init) {
    est.phase_init = true;
    est.phase_wrapped_prev = phase_wrapped;
    est.phase_unwrapped = phase_wrapped;
    est.phase_t_us_prev = now_us;
    est.phase_origin_mm = currentPhaseTrackMm();
    return;
  }

  if (radius >= MIN_PHASE_RADIUS) {
    float dphi = wrapPi(phase_wrapped - est.phase_wrapped_prev);
    float dt = (now_us > est.phase_t_us_prev) ? ((now_us - est.phase_t_us_prev) * 1e-6f) : 0.0f;

    if (dt > 0.0001f) {
      float dphi_pred = est.phase_vel_filt / (float)PHASE_SIGN * dt;
      float err = dphi - dphi_pred;
      if (err > PI)       dphi -= 2.0f * PI;
      else if (err < -PI) dphi += 2.0f * PI;
    }

    est.phase_wrapped_prev = phase_wrapped;
    est.phase_unwrapped += dphi;
    est.phase_t_us_prev = now_us;

    if (dt > 0.0001f) {
      float vel = (float)PHASE_SIGN * dphi / dt;
      est.phase_vel_filt += PHASE_VEL_ALPHA * (vel - est.phase_vel_filt);
    }
  }

  if (fabsf(est.accel_y_f) < STATIONARY_ACCEL_THRESH && fabsf(est.phase_vel_filt) < PHASE_VEL_DIR_ON) {
    est.phase_vel_filt *= STATIONARY_VEL_DECAY;
  }

  if (fabsf(est.phase_vel_filt) >= PHASE_VEL_DIR_ON) {
    est.motion_dir = signi(est.phase_vel_filt);
  } else if (fabsf(est.phase_vel_filt) <= PHASE_VEL_DIR_OFF) {
    est.motion_dir = 0;
  }
}

static void acceptHallEdge(int edge_dir) {
  est.hall_signed_edges += edge_dir;
  est.hall_anchor_mm = est.hall_signed_edges * HALL_MM_PER_EDGE;
  est.last_accept_pos_mm = est.hall_anchor_mm;
  est.last_accept_ms = millis();
  est.phase_origin_mm = currentPhaseTrackMm() - est.hall_anchor_mm;
}

static void processPendingHallEdges() {
  uint32_t raw_edges = 0;
  noInterrupts();
  raw_edges = g_hall_edge_total;
  interrupts();

  while (est.hall_raw_processed < raw_edges) {
    est.hall_raw_processed++;

    float mag_pos_mm = currentMagAlignedPosMm();
    float delta_from_last_edge_mm = mag_pos_mm - est.last_accept_pos_mm;

    int edge_dir = 0;

    if (delta_from_last_edge_mm >= DELTA_OVERRIDE_MM) {
      edge_dir = +1;
    } else if (delta_from_last_edge_mm <= -DELTA_OVERRIDE_MM) {
      edge_dir = -1;
    } else {
      if (est.motion_dir != 0) {
        edge_dir = est.motion_dir;
      }

      if (edge_dir == 0) {
        if (delta_from_last_edge_mm >= EDGE_ARM_MM) {
          edge_dir = +1;
        } else if (delta_from_last_edge_mm <= -EDGE_ARM_MM) {
          edge_dir = -1;
        }
      }
    }

    if (edge_dir > 0 && delta_from_last_edge_mm >= EDGE_ARM_MM) {
      acceptHallEdge(+1);
    } else if (edge_dir < 0 && delta_from_last_edge_mm <= -EDGE_ARM_MM) {
      acceptHallEdge(-1);
    }
  }
}

static void updatePositionOutput() {
  float mag_pos = currentMagAlignedPosMm();
  float sub = clampf(mag_pos - est.hall_anchor_mm, -MAX_SUBEDGE_MM, MAX_SUBEDGE_MM);
  est.position_mm = est.hall_anchor_mm + sub;
}

// ============================
// Data model
// ============================
struct Readings {
  uint32_t t_ms = 0;

  // Battery
  float bat_v = NAN;
  float bat_pct = NAN;

  // Generator
  float vgen_inst = 0.0f;
  float vgen_rms  = 0.0f;
  float vgen_pk   = 0.0f;

  // Rectified path
  float vrect  = 0.0f;
  float vshunt = 0.0f;
  float ishunt = 0.0f;

  // Estimated current
  float iest = 0.0f;

  // Power
  float p_rect = 0.0f;
  float p_bypass = 0.0f;

  // Hall sensor
  int hall_raw = 1;
  int hall_active = 0;
  uint32_t hall_edges_total = 0;
  uint32_t hall_last_period_us = 0;
  float hall_freq_hz = 0.0f;
  float hall_speed_mps = 0.0f;
  float hall_speed_kmh = 0.0f;
  float hall_speed_inst_mps = 0.0f;
  float hall_speed_inst_kmh = 0.0f;

  // Config snapshot
  float r_load  = DEFAULT_R_LOAD_OHM;
  float r_shunt = DEFAULT_R_SHUNT_OHM;

  // Translation
  float translation_cm = 0.0f;
  float translation_avg_speed_mps = 0.0f;

  // Mode
  const char* mode = "bypass";
};

static Readings R;

// RMS accumulators
static double vgen_sumsq = 0.0;
static uint32_t vgen_n = 0;
static float vgen_pk_mag = 0.0f;

// Rectified average power accumulator
static double prect_sum = 0.0;
static uint32_t dc_n = 0;

// Timing
static uint32_t last_bat_ms = 0;
static uint32_t last_tft_ms = 0;
static uint32_t window_start_ms = 0;

// ============================
// ADS non-blocking state
// ============================
enum class AdsStep : uint8_t {
  VGEN_DIFF_01 = 0,
  VRECT_AIN2   = 1,
  VSHUNT_AIN3  = 2
};

static AdsStep g_ads_step = AdsStep::VGEN_DIFF_01;
static bool g_ads_conversion_started = false;

// ============================
// TFT plot state
// ============================
static constexpr int TFT_W = 240;
static constexpr int TFT_H = 135;
static constexpr int TFT_STATUS_H = 22;
static constexpr int TFT_PLOT_X = 0;
static constexpr int TFT_PLOT_Y = TFT_STATUS_H;
static constexpr int TFT_PLOT_W = TFT_W;
static constexpr int TFT_PLOT_H = TFT_H - TFT_STATUS_H;
static constexpr int TFT_BUF_LEN = TFT_W;

static constexpr uint16_t TFT_GRAY = 0x7BEF;

static float tft_vgen_buf[TFT_BUF_LEN] = {0};
static uint16_t tft_vgen_head = 0;
static uint16_t tft_vgen_count = 0;

// ============================
// Helpers
// ============================
static inline float safeNum(float x) { return isfinite(x) ? x : 0.0f; }
static inline bool hasFinite(float x) { return isfinite(x); }

static void copySanitizedToken(char* dst, size_t dst_size, const String& src) {
  if (!dst || dst_size == 0) return;

  size_t j = 0;
  for (size_t i = 0; i < src.length() && j + 1 < dst_size; ++i) {
    const char c = src[i];
    const bool ok = (c >= 'a' && c <= 'z') ||
                    (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') ||
                    c == '_' || c == '-' || c == '.';
    if (ok) dst[j++] = c;
  }
  dst[j] = '\0';
}

static void clearExperimentState() {
  g_exp.active = false;
  g_exp.run_id[0] = '\0';
  g_exp.amplitude_cmd_m = NAN;
  g_exp.period_cmd_s = NAN;
  g_exp.repeat_idx = -1;
  g_exp.started_t_ms = 0;
}

static void ensureExperimentRunId() {
  if (g_exp.run_id[0] != '\0') return;
  snprintf(g_exp.run_id, sizeof(g_exp.run_id), "run_%lu", (unsigned long)millis());
}

static void refreshHallNow() {
  int raw = gpio_get_level((gpio_num_t)HALL_PIN);
  R.hall_raw = raw ? 1 : 0;
  R.hall_active = (raw == LOW) ? 1 : 0;
}

static void snapshotHallCounters() {
  uint32_t last_edge_us = 0;
  uint32_t last_period_us = 0;

  noInterrupts();
  R.hall_edges_total = g_hall_edge_total;
  last_period_us = g_hall_last_period_us;
  last_edge_us = g_hall_last_edge_us;
  interrupts();

  R.hall_last_period_us = last_period_us;

  const uint32_t now_us = micros();
  const uint32_t idle_us = now_us - last_edge_us;
  const uint32_t idle_timeout_us = (last_period_us > 0)
    ? max(HALL_IDLE_TIMEOUT_MIN_US, last_period_us * HALL_IDLE_TIMEOUT_MULTIPLIER)
    : HALL_IDLE_TIMEOUT_MIN_US;

  if (last_edge_us == 0 || last_period_us == 0 || idle_us > idle_timeout_us) {
    R.hall_speed_inst_mps = 0.0f;
    R.hall_speed_inst_kmh = 0.0f;
  } else {
    R.hall_speed_inst_mps = (HALL_METERS_PER_EDGE * 1000000.0f) / (float)last_period_us;
    R.hall_speed_inst_kmh = R.hall_speed_inst_mps * 3.6f;
  }
}

static void printUrl() {
  if (wifi_is_ap) {
    Serial.print("Web UI: http://");
    Serial.print(WiFi.softAPIP());
    Serial.println("/");
  } else if (WiFi.status() == WL_CONNECTED) {
    Serial.print("Web UI: http://");
    Serial.print(WiFi.localIP());
    Serial.println("/");
  } else {
    Serial.println("WiFi not connected yet...");
  }
}

static void startWiFi() {
  bool ok = false;
  wifi_is_ap = false;

  if (strlen(WIFI_SSID) > 0) {
    WiFi.mode(WIFI_STA);
    WiFi.begin(WIFI_SSID, WIFI_PASS);

    Serial.print("WiFi connecting");
    uint32_t t0 = millis();
    while (WiFi.status() != WL_CONNECTED && (millis() - t0) < 12000) {
      delay(250);
      Serial.print(".");
    }
    Serial.println();

    if (WiFi.status() == WL_CONNECTED) {
      ok = true;
      Serial.println("WiFi STA connected.");
    }
  }

  if (!ok) {
    WiFi.mode(WIFI_AP);
    WiFi.softAP(AP_SSID, AP_PASS);
    wifi_is_ap = true;
    delay(100);
    Serial.println("WiFi AP started.");
  }

  if (MDNS.begin("feather-genmon")) {
    Serial.println("mDNS: http://feather-genmon.local/");
  }

  printUrl();
}

static bool isDeviceLoggingActive() {
  if (g_logging_active) {
    if ((uint32_t)(millis() - g_logging_last_ping_ms) > LOGGING_ACTIVE_TIMEOUT_MS) {
      g_logging_active = false;
    }
  }
  return g_logging_active;
}

static bool currentTftEffectiveEnabled() {
  return tft_ok && g_tft_user_enabled && !isDeviceLoggingActive();
}

static void applyTftState() {
  if (!tft_ok) return;

  bool want_on = currentTftEffectiveEnabled();
  if (want_on != g_tft_backlight_on) {
    digitalWrite(TFT_BACKLITE, want_on ? HIGH : LOW);
    g_tft_backlight_on = want_on;
  }
}

static void resetRectifiedState() {
  R.vrect = 0.0f;
  R.vshunt = 0.0f;
  R.ishunt = 0.0f;
  R.p_rect = 0.0f;
  prect_sum = 0.0;
  dc_n = 0;
}

static void updateDerivedReadings() {
  R.r_load = g_r_load_ohm;
  R.r_shunt = g_r_shunt_ohm;
  R.mode = modeSettingStr(g_mode_setting);

  const float r_ext = R.r_load + R.r_shunt;

  if (g_mode_setting == ModeSetting::BYPASS) {
    R.iest = (r_ext > 0.0f) ? (R.vgen_rms / r_ext) : 0.0f;
    R.p_bypass = R.vgen_rms * R.iest;
  } else {
    R.iest = (r_ext > 0.0f) ? (R.vrect / r_ext) : 0.0f;
    R.p_bypass = 0.0f;
  }
}

// ============================
// TFT helpers
// ============================
static void tftPushVgen(float v) {
  tft_vgen_buf[tft_vgen_head] = v;
  tft_vgen_head = (tft_vgen_head + 1) % TFT_BUF_LEN;
  if (tft_vgen_count < TFT_BUF_LEN) tft_vgen_count++;
}

static float tftGetVgenAt(uint16_t i) {
  uint16_t start = (tft_vgen_head + TFT_BUF_LEN - tft_vgen_count) % TFT_BUF_LEN;
  uint16_t idx = (start + i) % TFT_BUF_LEN;
  return tft_vgen_buf[idx];
}

static void initTFT() {
  pinMode(TFT_I2C_POWER, OUTPUT);
  digitalWrite(TFT_I2C_POWER, HIGH);

  pinMode(TFT_BACKLITE, OUTPUT);
  digitalWrite(TFT_BACKLITE, LOW);
  g_tft_backlight_on = false;

  delay(10);

  tft.init(135, 240);
  tft.setRotation(3);
  tft.fillScreen(ST77XX_BLACK);
  tft.setTextWrap(false);

  tft_ok = true;
  applyTftState();
}

static void drawTFTWaveform() {
  if (!tft_ok || !currentTftEffectiveEnabled()) return;

  const int midY = TFT_PLOT_Y + TFT_PLOT_H / 2;
  float maxAbs = 1.0f;

  for (uint16_t i = 0; i < tft_vgen_count; i++) {
    float av = fabsf(tftGetVgenAt(i));
    if (av > maxAbs) maxAbs = av;
  }

  tftCanvas.fillScreen(ST77XX_BLACK);
  tftCanvas.setTextWrap(false);
  tftCanvas.setTextSize(1);

  tftCanvas.setTextColor(ST77XX_WHITE);
  tftCanvas.setCursor(0, 0);
  tftCanvas.print("Vgen ");
  tftCanvas.print(R.vgen_inst, 1);
  tftCanvas.print("V");

  tftCanvas.setTextColor(ST77XX_CYAN);
  tftCanvas.setCursor(0, 10);
  tftCanvas.print("RMS ");
  tftCanvas.print(R.vgen_rms, 1);
  tftCanvas.print(" PK ");
  tftCanvas.print(R.vgen_pk, 1);

  tftCanvas.setTextColor(ST77XX_YELLOW);
  tftCanvas.setCursor(TFT_W - 96, 0);
  tftCanvas.print("D5 ");
  tftCanvas.print(R.hall_raw ? "HI " : "LO ");
  tftCanvas.print(R.hall_edges_total);

  tftCanvas.drawRect(TFT_PLOT_X, TFT_PLOT_Y, TFT_PLOT_W, TFT_PLOT_H, ST77XX_BLUE);
  tftCanvas.drawFastHLine(TFT_PLOT_X + 1, midY, TFT_PLOT_W - 2, TFT_GRAY);

  if (tft_vgen_count >= 2) {
    for (uint16_t i = 1; i < tft_vgen_count; i++) {
      float v0 = tftGetVgenAt(i - 1);
      float v1 = tftGetVgenAt(i);

      int x0 = TFT_PLOT_X + ((int32_t)(i - 1) * (TFT_PLOT_W - 2)) / (tft_vgen_count - 1) + 1;
      int x1 = TFT_PLOT_X + ((int32_t)(i)     * (TFT_PLOT_W - 2)) / (tft_vgen_count - 1) + 1;

      int y0 = midY - (int)((v0 / maxAbs) * ((TFT_PLOT_H / 2) - 3));
      int y1 = midY - (int)((v1 / maxAbs) * ((TFT_PLOT_H / 2) - 3));

      if (y0 < TFT_PLOT_Y + 1) y0 = TFT_PLOT_Y + 1;
      if (y0 > TFT_PLOT_Y + TFT_PLOT_H - 2) y0 = TFT_PLOT_Y + TFT_PLOT_H - 2;
      if (y1 < TFT_PLOT_Y + 1) y1 = TFT_PLOT_Y + 1;
      if (y1 > TFT_PLOT_Y + TFT_PLOT_H - 2) y1 = TFT_PLOT_Y + TFT_PLOT_H - 2;

      tftCanvas.drawLine(x0, y0, x1, y1, ST77XX_GREEN);
    }
  }

  tft.drawRGBBitmap(0, 0, tftCanvas.getBuffer(), TFT_W, TFT_H);
}

// ============================
// ADS non-blocking service
// ============================
static void startNextAdsConversion() {
  if (!ads_ok) return;

  setI2CFast();

  switch (g_ads_step) {
    case AdsStep::VGEN_DIFF_01:
      ads.startADCReading(ADS1X15_REG_CONFIG_MUX_DIFF_0_1, false);
      break;

    case AdsStep::VRECT_AIN2:
      ads.startADCReading(ADS1X15_REG_CONFIG_MUX_SINGLE_2, false);
      break;

    case AdsStep::VSHUNT_AIN3:
      ads.startADCReading(ADS1X15_REG_CONFIG_MUX_SINGLE_3, false);
      break;
  }

  g_ads_conversion_started = true;
}

static void serviceAdsNonBlocking() {
  if (!ads_ok) return;

  if (!g_ads_conversion_started) {
    startNextAdsConversion();
    return;
  }

  if (!ads.conversionComplete()) {
    return;
  }

  const int16_t raw = ads.getLastConversionResults();

  switch (g_ads_step) {
    case AdsStep::VGEN_DIFF_01: {
      const float v_adc_diff = ads.computeVolts(raw);
      const float vgen = VGEN_GAIN * v_adc_diff;

      R.vgen_inst = vgen;
      tftPushVgen(vgen);

      vgen_sumsq += (double)vgen * (double)vgen;
      vgen_n++;

      const float av = fabsf(vgen);
      if (av > vgen_pk_mag) vgen_pk_mag = av;

      g_ads_step = AdsStep::VRECT_AIN2;
      break;
    }

    case AdsStep::VRECT_AIN2: {
      const float v2 = ads.computeVolts(raw);
      R.vrect = VRECT_GAIN * v2;
      g_ads_step = AdsStep::VSHUNT_AIN3;
      break;
    }

    case AdsStep::VSHUNT_AIN3: {
      const float v3 = ads.computeVolts(raw);
      R.vshunt = v3;

      const float rsh = g_r_shunt_ohm;
      R.ishunt = (rsh > 0.0f) ? (R.vshunt / rsh) : 0.0f;

      if (g_mode_setting == ModeSetting::RECTIFIED) {
        prect_sum += (double)R.vrect * (double)R.ishunt;
        dc_n++;
      }

      updateDerivedReadings();
      g_ads_step = AdsStep::VGEN_DIFF_01;
      break;
    }
  }

  startNextAdsConversion();
}

static void sampleBattery() {
  if (!lc_ok) return;

  setI2CSlow();
  R.bat_v   = lc.cellVoltage();
  R.bat_pct = lc.cellPercent();
  setI2CFast();
}

static void endWindowCompute(float window_s) {
  if (vgen_n > 0) {
    R.vgen_rms = sqrtf((float)(vgen_sumsq / (double)vgen_n));
    R.vgen_pk  = vgen_pk_mag;
  } else {
    R.vgen_rms = 0.0f;
    R.vgen_pk  = 0.0f;
  }
  vgen_sumsq = 0.0;
  vgen_n = 0;
  vgen_pk_mag = 0.0f;

  if (g_mode_setting == ModeSetting::RECTIFIED && dc_n > 0) {
    R.p_rect = (float)(prect_sum / (double)dc_n);
  } else {
    R.p_rect = 0.0f;
  }

  prect_sum = 0.0;
  dc_n = 0;

  uint32_t hall_edges_window = 0;
  noInterrupts();
  hall_edges_window = g_hall_edge_since_window;
  g_hall_edge_since_window = 0;
  interrupts();

  if (window_s > 0.0f) {
    R.hall_freq_hz = (float)hall_edges_window / window_s;
    R.hall_speed_mps = R.hall_freq_hz * HALL_METERS_PER_EDGE;
    R.hall_speed_kmh = R.hall_speed_mps * 3.6f;
  } else {
    R.hall_freq_hz = 0.0f;
    R.hall_speed_mps = 0.0f;
    R.hall_speed_kmh = 0.0f;
  }

  updateDerivedReadings();

  R.translation_cm = est.position_mm * 0.1f;
  R.translation_avg_speed_mps = R.hall_speed_mps;
}

// ============================
// Minimal HTML UI
// ============================
static const char INDEX_HTML[] PROGMEM = R"HTML(
<!doctype html>
<html>
<head>
  <meta charset="utf-8"/>
  <meta name="viewport" content="width=device-width,initial-scale=1"/>
  <title>Feather Generator Monitor</title>
  <style>
    :root {
      --bg: #0f172a;
      --panel: rgba(15, 23, 42, 0.78);
      --panel-2: rgba(30, 41, 59, 0.82);
      --border: rgba(148, 163, 184, 0.18);
      --text: #e5eefc;
      --muted: #93a4c2;
      --accent: #38bdf8;
      --accent-2: #818cf8;
      --ok: #22c55e;
      --danger: #ef4444;
      --shadow: 0 16px 38px rgba(2, 8, 23, 0.45);
    }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      min-height: 100%;
      font-family: Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      color: var(--text);
      background:
        radial-gradient(circle at top left, rgba(56,189,248,0.16), transparent 22%),
        radial-gradient(circle at top right, rgba(129,140,248,0.18), transparent 20%),
        linear-gradient(180deg, #0b1220 0%, #0f172a 100%);
    }
    body { padding: 8px; }
    .page-title {
      margin: 0 0 8px 0;
      padding: 8px 12px;
      font-size: clamp(1rem, 1vw + 0.3rem, 1.25rem);
      letter-spacing: 0.01em;
      color: var(--text);
    }
    .grid { display: grid; grid-template-columns: 1fr; gap: 8px; }
    .plot-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; }
    .card {
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 10px;
      background: linear-gradient(180deg, var(--panel) 0%, var(--panel-2) 100%);
      box-shadow: var(--shadow);
      backdrop-filter: blur(16px);
    }
    .row { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
    .kv {
      min-width: 145px;
      padding: 6px 8px;
      border-radius: 10px;
      background: rgba(2, 8, 23, 0.22);
      border: 1px solid rgba(148,163,184,0.08);
    }
    .k { color: var(--muted); font-size: 11px; }
    .v { font-size: 16px; font-weight: 700; color: var(--text); }
    canvas {
      width: 100% !important;
      height: 190px !important;
      border-radius: 10px;
      background: rgba(2,8,23,0.34);
      border: 1px solid rgba(148,163,184,0.10);
      margin-top: 6px;
    }
    .small { color: var(--muted); font-size: 11px; line-height: 1.35; margin-top: 6px; }
    .controls { display:flex; flex-wrap:wrap; gap:8px; align-items:center; margin-top:8px; }
    .pill {
      border:1px solid rgba(148,163,184,0.18);
      border-radius:999px;
      padding:5px 9px;
      font-size:12px;
      display:flex;
      gap:7px;
      align-items:center;
      flex-wrap:wrap;
      color: var(--text);
      background: rgba(2,8,23,0.24);
    }
    button {
      border:1px solid rgba(148,163,184,0.18);
      background: linear-gradient(180deg, rgba(51,65,85,0.72), rgba(30,41,59,0.88));
      color: var(--text);
      border-radius:10px;
      padding:7px 9px;
      cursor:pointer;
      transition: transform 0.08s ease, border-color 0.12s ease, box-shadow 0.12s ease, background-color 0.12s ease;
    }
    button:hover {
      border-color: rgba(148,163,184,0.34);
      box-shadow: 0 0 0 2px rgba(56,189,248,0.08) inset;
    }
    button:active { transform: translateY(1px); }
    button:disabled { opacity:0.5; cursor:not-allowed; }
    #btnStartLog, #btnSetMode, #btnSetLoad, #btnSetShunt, #btnStartExp {
      background: linear-gradient(180deg, #0ea5e9, #2563eb);
      border-color: rgba(56,189,248,0.45);
      color: white;
    }
    #btnExportLog {
      background: linear-gradient(180deg, #6366f1, #4f46e5);
      border-color: rgba(129,140,248,0.45);
      color: white;
    }
    #btnStopExp {
      background: linear-gradient(180deg, #ef4444, #b91c1c);
      border-color: rgba(239,68,68,0.45);
      color: white;
    }
    .btn-ok { background: linear-gradient(180deg, #22c55e, #15803d) !important; border-color: rgba(34,197,94,0.65) !important; color: white !important; }
    .btn-err { background: linear-gradient(180deg, #ef4444, #b91c1c) !important; border-color: rgba(239,68,68,0.65) !important; color: white !important; }
    input[type="number"], input[type="text"], select {
      padding: 6px 7px;
      border-radius: 10px;
      border: 1px solid rgba(148,163,184,0.18);
      background: rgba(15,23,42,0.85);
      color: var(--text);
      outline: none;
    }
    input[type="number"] { width:100px; }
    input[type="text"] { width:140px; }
    input[type="number"]:focus, input[type="text"]:focus, select:focus {
      border-color: rgba(56,189,248,0.65);
      box-shadow: 0 0 0 2px rgba(56,189,248,0.10);
    }
    .toggles { display:flex; flex-wrap:wrap; gap:6px; margin-top:8px; }
    label.toggle {
      border:1px solid rgba(148,163,184,0.18);
      border-radius:999px;
      padding:5px 9px;
      font-size:11px;
      display:flex;
      gap:6px;
      align-items:center;
      cursor:pointer;
      user-select:none;
      color: var(--text);
      background: rgba(2,8,23,0.24);
    }
    label.toggle input { cursor:pointer; accent-color: var(--accent); }
    @media (max-width: 900px) {
      .plot-grid { grid-template-columns: 1fr; }
      .kv { min-width: 135px; }
      canvas { height: 180px !important; }
    }
  </style>
  <script src="https://cdn.jsdelivr.net/npm/chart.js"></script>
</head>
<body>
  <h2 class="page-title">Feather Generator Monitor</h2>

  <div class="grid">
    <div class="card">
      <div class="row">
        <div class="kv"><div class="k">Mode</div><div class="v" id="mode">—</div></div>
        <div class="kv"><div class="k">Battery</div><div class="v" id="bat">—</div></div>
        <div class="kv"><div class="k">Load (Ω)</div><div class="v" id="rload_read">—</div></div>
        <div class="kv"><div class="k">Shunt (Ω)</div><div class="v" id="rshunt_read">—</div></div>
        <div class="kv"><div class="k">Run ID</div><div class="v" id="run_id_read">—</div></div>
        <div class="kv"><div class="k">Amplitude cmd</div><div class="v" id="amp_read">—</div></div>
        <div class="kv"><div class="k">Period cmd</div><div class="v" id="period_read">—</div></div>
        <div class="kv"><div class="k">Repeat</div><div class="v" id="repeat_read">—</div></div>
        <div class="kv"><div class="k">Experiment</div><div class="v" id="exp_state">inactive</div></div>
        <div class="kv"><div class="k">Logging</div><div class="v" id="log_state">idle</div></div>
        <div class="kv"><div class="k">Logged samples</div><div class="v" id="log_count">0</div></div>
        <div class="kv"><div class="k">TFT</div><div class="v" id="tft_state">—</div></div>
      </div>

      <div class="controls">
        <button id="btnPause">Pause</button>
        <button id="btnClear">Clear charts</button>
        <button id="btnStartLog">Start logging</button>
        <button id="btnStopLog" disabled>Stop logging</button>
        <button id="btnExportLog" disabled>Export CSV</button>
        <button id="btnClearLog">Clear log</button>
        <button id="btnTftToggle">Disable TFT</button>

        <div class="pill">
          <span>Poll</span>
          <select id="pollSel">
            <option value="5">5 ms</option>
            <option value="10" selected>10 ms</option>
            <option value="20">20 ms</option>
            <option value="50">50 ms</option>
            <option value="100">100 ms</option>
            <option value="200">200 ms</option>
          </select>
        </div>

        <div class="pill">
          <span>History</span>
          <select id="historySel">
            <option value="10">10 s</option>
            <option value="30">30 s</option>
            <option value="60" selected>60 s</option>
            <option value="120">120 s</option>
          </select>
        </div>

        <div class="pill">
          <span>Mode</span>
          <select id="modeSel">
            <option value="bypass">Bypass</option>
            <option value="rectified" selected>Rectified</option>
          </select>
          <button id="btnSetMode">Apply</button>
        </div>

        <div class="pill">
          <span>Set load Ω</span>
          <input id="rload" type="number" min="0.1" step="0.1" value="10.0"/>
          <button id="btnSetLoad">Apply</button>
        </div>

        <div class="pill">
          <span>Set shunt Ω</span>
          <input id="rshunt" type="number" min="0.001" step="0.001" value="0.200"/>
          <button id="btnSetShunt">Apply</button>
        </div>
      </div>

      <div class="controls">
        <div class="pill"><span>Run ID</span><input id="runId" type="text" placeholder="run_001"/></div>
        <div class="pill"><span>Amp m</span><input id="ampCmd" type="number" min="0" step="0.001" placeholder="0.5"/></div>
        <div class="pill"><span>Period s</span><input id="periodCmd" type="number" min="0" step="0.001" placeholder="4.0"/></div>
        <div class="pill"><span>Repeat</span><input id="repeatIdx" type="number" step="1" min="0" placeholder="0"/></div>
        <button id="btnStartExp">Start experiment</button>
        <button id="btnStopExp">Stop experiment</button>
      </div>
    </div>

    <div class="plot-grid">
      <div class="card">
        <div class="k">Voltages</div>
        <div class="toggles" id="togV"></div>
        <canvas id="chartV"></canvas>
      </div>

      <div class="card">
        <div class="k">Currents</div>
        <div class="toggles" id="togI"></div>
        <canvas id="chartI"></canvas>
      </div>

      <div class="card">
        <div class="k">Power</div>
        <div class="toggles" id="togP"></div>
        <div class="row" style="margin-top:8px;">
          <div class="kv"><div class="k">Avg power (window)</div><div class="v" id="power_avg_window">—</div></div>
          <div class="kv"><div class="k">Window</div><div class="v" id="power_window_len">—</div></div>
        </div>
        <canvas id="chartP"></canvas>
      </div>

      <div class="card">
        <div class="k">Translation</div>
        <div class="toggles" id="togTrans"></div>
        <div class="row" style="margin-top:8px;">
          <div class="kv"><div class="k">Avg speed (window)</div><div class="v" id="trans_avg_speed">—</div></div>
          <button id="btnZero">Zero position</button>
        </div>
        <canvas id="chartTrans"></canvas>
      </div>
    </div>
  </div>

<script>
const MAX_LOG_ROWS = 200000;
const HARD_MAX_POINTS = 8000;
const LOGGING_HEARTBEAT_MS = 1000;

let paused = false;
let pollMs = 10;
let historyWindowSec = 60;

let dirtyLoad = false, dirtyShunt = false, dirtyMode = false;
let logging = false;
let loggingSource = '';
let logRows = [];
let lastLoggedTms = -1;
let logSessionStartIso = '';
let lastData = null;
let expAutoFollowArmed = false;
let lastLoggingHeartbeatMs = 0;

const FIXED_LOG_COLUMNS = [
  'recv_iso',
  'pc_recv_unix_ms',
  'device_t_ms',
  'experiment_active',
  'run_id',
  'amplitude_cmd_m',
  'period_cmd_s',
  'repeat_idx',
  'mode',
  'rload_ohm',
  'rshunt_ohm',
  'vgen_inst',
  'vgen_rms',
  'vgen_pk',
  'vrect',
  'vshunt',
  'ishunt',
  'iest',
  'p_rect',
  'p_bypass',
  'hall_freq_hz',
  'hall_speed_mps',
  'hall_speed_kmh',
  'hall_speed_inst_mps',
  'hall_speed_inst_kmh',
  'hall_edges_total',
  'hall_last_period_us',
  'translation_cm',
  'translation_avg_speed_mps',
  'bat_v',
  'bat_pct'
];

const SERIES = {
  V: [
    { label:'Vgen_inst', on:true  },
    { label:'Vgen_rms',  on:true  },
    { label:'Vgen_pk',   on:false },
    { label:'Vrect',     on:true  },
    { label:'Vshunt',    on:false }
  ],
  I: [
    { label:'Ishunt',    on:true  },
    { label:'Iest',      on:true  }
  ],
  VEL: [
    { label:'Translation_cm', on:true  }
  ],
  P: [
    { label:'P_rect_avg', on:true  },
    { label:'P_bypass',   on:false }
  ]
};

const SERIES_COLORS = {
  'Vgen_inst': '#38bdf8',
  'Vgen_rms': '#818cf8',
  'Vgen_pk': '#22c55e',
  'Vrect': '#f59e0b',
  'Vshunt': '#f97316',
  'Ishunt': '#38bdf8',
  'Iest': '#22c55e',
  'Translation_cm': '#38bdf8',
  'P_rect_avg': '#f59e0b',
  'P_bypass': '#ef4444'
};

function makeChart(ctx, seriesCfg) {
  return new Chart(ctx, {
    type: 'line',
    data: {
      labels: [],
      datasets: seriesCfg.map(s => ({
        label: s.label,
        data: [],
        tension: 0.15,
        pointRadius: 0,
        borderWidth: 2,
        borderColor: SERIES_COLORS[s.label] || '#38bdf8',
        backgroundColor: 'transparent',
        hidden: !s.on
      }))
    },
    options: {
      animation: false,
      responsive: true,
      maintainAspectRatio: false,
      interaction: { intersect: false, mode: 'nearest' },
      plugins: {
        legend: {
          display: true,
          labels: {
            color: '#e5eefc',
            boxWidth: 12,
            boxHeight: 12,
            usePointStyle: false
          }
        }
      },
      scales: {
        x: {
          display: false,
          grid: { color: 'rgba(148,163,184,0.10)' },
          ticks: { color: '#93a4c2' }
        },
        y: {
          grid: { color: 'rgba(148,163,184,0.12)' },
          ticks: { color: '#93a4c2' }
        }
      }
    }
  });
}

const cV     = makeChart(document.getElementById('chartV'), SERIES.V);
const cI     = makeChart(document.getElementById('chartI'), SERIES.I);
const cTrans = makeChart(document.getElementById('chartTrans'), SERIES.VEL);
const cP     = makeChart(document.getElementById('chartP'), SERIES.P);

[cV, cI, cTrans, cP].forEach(chart => { chart._tms = []; });

function trimChartByTime(chart) {
  if (!chart._tms || !chart._tms.length) return;
  const newestTms = chart._tms[chart._tms.length - 1];
  const cutoffTms = newestTms - historyWindowSec * 1000;

  while (chart._tms.length && chart._tms[0] < cutoffTms) {
    chart._tms.shift();
    chart.data.labels.shift();
    for (const ds of chart.data.datasets) ds.data.shift();
  }

  while (chart._tms.length > HARD_MAX_POINTS) {
    chart._tms.shift();
    chart.data.labels.shift();
    for (const ds of chart.data.datasets) ds.data.shift();
  }
}

function pushPoint(chart, tMs, label, values) {
  if (!Array.isArray(chart._tms)) chart._tms = [];
  chart._tms.push(tMs);
  chart.data.labels.push(label);
  for (let i = 0; i < chart.data.datasets.length; i++) {
    chart.data.datasets[i].data.push(values[i]);
  }
  trimChartByTime(chart);
  chart.update('none');
}

function pickPowerSummaryDataset(chart) {
  const visible = chart.data.datasets.filter(ds => !ds.hidden);
  if (!visible.length) return null;

  if (lastData && lastData.mode === 'rectified') {
    const ds = visible.find(d => d.label === 'P_rect_avg');
    if (ds) return ds;
  }
  if (lastData && lastData.mode === 'bypass') {
    const ds = visible.find(d => d.label === 'P_bypass');
    if (ds) return ds;
  }
  return visible[0];
}

function computeVisibleTimeWeightedAverage(chart, dataset) {
  if (!chart || !dataset || !Array.isArray(chart._tms)) {
    return { avg: NaN, windowSec: NaN };
  }

  const tms = chart._tms;
  const vals = dataset.data;
  if (!tms.length || !vals.length || tms.length !== vals.length) {
    return { avg: NaN, windowSec: NaN };
  }

  let firstIdx = -1;
  for (let i = 0; i < vals.length; i++) {
    if (Number.isFinite(vals[i])) {
      firstIdx = i;
      break;
    }
  }
  if (firstIdx < 0) return { avg: NaN, windowSec: NaN };

  let lastIdx = firstIdx;
  for (let i = vals.length - 1; i >= firstIdx; i--) {
    if (Number.isFinite(vals[i])) {
      lastIdx = i;
      break;
    }
  }

  if (lastIdx === firstIdx) {
    return { avg: vals[firstIdx], windowSec: 0.0 };
  }

  let area = 0.0;
  let usedMs = 0.0;
  for (let i = firstIdx + 1; i <= lastIdx; i++) {
    const y0 = vals[i - 1];
    const y1 = vals[i];
    const dtMs = tms[i] - tms[i - 1];
    if (!Number.isFinite(y0) || !Number.isFinite(y1) || !(dtMs > 0)) continue;
    area += 0.5 * (y0 + y1) * dtMs;
    usedMs += dtMs;
  }

  if (!(usedMs > 0)) {
    return { avg: vals[lastIdx], windowSec: 0.0 };
  }

  return { avg: area / usedMs, windowSec: usedMs / 1000.0 };
}

function updatePowerSummary() {
  const ds = pickPowerSummaryDataset(cP);
  if (!ds) {
    setText('power_avg_window', '—');
    setText('power_window_len', '—');
    return;
  }

  const stats = computeVisibleTimeWeightedAverage(cP, ds);
  setText('power_avg_window', Number.isFinite(stats.avg) ? `${stats.avg.toFixed(3)} W` : '—');
  setText('power_window_len', Number.isFinite(stats.windowSec) ? `${stats.windowSec.toFixed(1)} s` : '—');
}

function makeToggles(containerId, chart) {
  const el = document.getElementById(containerId);
  el.innerHTML = '';
  chart.data.datasets.forEach((ds) => {
    const lab = document.createElement('label');
    lab.className = 'toggle';

    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = !ds.hidden;
    cb.addEventListener('change', () => {
      ds.hidden = !cb.checked;
      chart.update('none');
      if (chart === cP) updatePowerSummary();
    });

    const sp = document.createElement('span');
    sp.textContent = ds.label;

    lab.appendChild(cb);
    lab.appendChild(sp);
    el.appendChild(lab);
  });
}

makeToggles('togV', cV);
makeToggles('togI', cI);
makeToggles('togTrans', cTrans);
makeToggles('togP', cP);

function clearChart(chart) {
  chart.data.labels = [];
  chart._tms = [];
  for (const ds of chart.data.datasets) ds.data = [];
  chart.update('none');
  if (chart === cP) updatePowerSummary();
}

function setText(id, txt) {
  const el = document.getElementById(id);
  if (el) el.textContent = txt;
}

function fmtMaybe(v, digits=3, suffix='') {
  return (Number.isFinite(v) && v >= 0) ? `${v.toFixed(digits)}${suffix}` : '—';
}

function updateTftUi(j) {
  if (!j) return;

  const btn = document.getElementById('btnTftToggle');
  const userEnabled = !!j.tft_user_enabled;
  const effectiveEnabled = !!j.tft_effective_enabled;
  const loggingForced = !!j.device_logging_active;

  if (loggingForced) {
    setText('tft_state', userEnabled ? 'forced off (logging)' : 'off (logging)');
  } else {
    setText('tft_state', effectiveEnabled ? 'on' : 'off');
  }

  btn.textContent = userEnabled ? 'Disable TFT' : 'Enable TFT';
}

function updateLogUi() {
  const state = logging ? `logging (${loggingSource || 'manual'})` : (logRows.length ? 'stopped' : 'idle');
  document.getElementById('log_state').textContent = state;
  document.getElementById('log_count').textContent = String(logRows.length);
  document.getElementById('btnStartLog').disabled  = logging;
  document.getElementById('btnStopLog').disabled   = !logging;
  document.getElementById('btnExportLog').disabled = logging || (logRows.length === 0);
}

function notifyDeviceLoggingState(active) {
  const now = Date.now();
  if (active) {
    lastLoggingHeartbeatMs = now;
    fetch('/logging?active=1', { cache: 'no-store' }).catch(() => {});
  } else {
    fetch('/logging?active=0', { cache: 'no-store' }).catch(() => {});
  }
}

function startLogging(source='manual') {
  logRows = [];
  lastLoggedTms = -1;
  logSessionStartIso = new Date().toISOString();
  logging = true;
  loggingSource = source;
  updateLogUi();
  notifyDeviceLoggingState(true);
}

function stopLogging() {
  logging = false;
  loggingSource = '';
  updateLogUi();
  notifyDeviceLoggingState(false);
}

function clearLog() {
  logging = false;
  loggingSource = '';
  logRows = [];
  lastLoggedTms = -1;
  logSessionStartIso = '';
  updateLogUi();
  notifyDeviceLoggingState(false);
}

function csvCell(v) {
  if (v === null || v === undefined) return '';
  if (typeof v === 'number') return Number.isFinite(v) ? String(v) : '';
  if (typeof v === 'boolean') return v ? '1' : '0';
  const s = String(v);
  if (/[",\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

function buildLogFilename() {
  const stamp = (logSessionStartIso || new Date().toISOString()).replace(/[:.]/g, '-');
  const runId = lastData && lastData.run_id ? String(lastData.run_id) : '';
  if (runId) return `feather_genmon_${runId}_${stamp}.csv`;
  return `feather_genmon_log_${stamp}.csv`;
}

function exportCsv() {
  if (logging) {
    alert('Stop logging before exporting.');
    return;
  }
  if (!logRows.length) {
    alert('No logged samples to export.');
    return;
  }

  const lines = [];
  lines.push(FIXED_LOG_COLUMNS.join(','));
  for (const row of logRows) lines.push(FIXED_LOG_COLUMNS.map(k => csvCell(row[k])).join(','));

  const csv = lines.join('\n');
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);

  const a = document.createElement('a');
  a.href = url;
  a.download = buildLogFilename();
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  URL.revokeObjectURL(url);
}

function modeOrNull(j, key, activeModes) {
  if (!activeModes.includes(j.mode)) return null;
  const v = j[key];
  return Number.isFinite(v) ? v : null;
}

function captureLogRow(j) {
  if (!logging) return;
  if (j.t_ms === lastLoggedTms) return;

  if (logRows.length >= MAX_LOG_ROWS) {
    logging = false;
    loggingSource = '';
    updateLogUi();
    notifyDeviceLoggingState(false);
    alert(`Logging stopped because the browser-side log reached ${MAX_LOG_ROWS} rows. Export or clear the log before starting again.`);
    return;
  }

  lastLoggedTms = j.t_ms;
  const now = new Date();
  const row = {
    recv_iso: now.toISOString(),
    pc_recv_unix_ms: now.getTime(),
    device_t_ms: j.t_ms,
    experiment_active: !!j.experiment_active,
    run_id: j.run_id || '',
    amplitude_cmd_m: (Number.isFinite(j.amplitude_cmd_m) && j.amplitude_cmd_m >= 0) ? j.amplitude_cmd_m : null,
    period_cmd_s: (Number.isFinite(j.period_cmd_s) && j.period_cmd_s >= 0) ? j.period_cmd_s : null,
    repeat_idx: (Number.isFinite(j.repeat_idx) && j.repeat_idx >= 0) ? j.repeat_idx : null,
    mode: j.mode,
    rload_ohm: Number.isFinite(j.rload) ? j.rload : null,
    rshunt_ohm: Number.isFinite(j.rshunt) ? j.rshunt : null,
    vgen_inst: Number.isFinite(j.vgen_inst) ? j.vgen_inst : null,
    vgen_rms: Number.isFinite(j.vgen_rms) ? j.vgen_rms : null,
    vgen_pk: Number.isFinite(j.vgen_pk) ? j.vgen_pk : null,
    vrect: modeOrNull(j, 'vrect', ['rectified']),
    vshunt: modeOrNull(j, 'vshunt', ['rectified']),
    ishunt: modeOrNull(j, 'ishunt', ['rectified']),
    iest: Number.isFinite(j.iest) ? j.iest : null,
    p_rect: modeOrNull(j, 'p_rect', ['rectified']),
    p_bypass: modeOrNull(j, 'p_bypass', ['bypass']),
    hall_freq_hz: Number.isFinite(j.hall_freq_hz) ? j.hall_freq_hz : null,
    hall_speed_mps: Number.isFinite(j.hall_speed_mps) ? j.hall_speed_mps : null,
    hall_speed_kmh: Number.isFinite(j.hall_speed_kmh) ? j.hall_speed_kmh : null,
    hall_speed_inst_mps: Number.isFinite(j.hall_speed_inst_mps) ? j.hall_speed_inst_mps : null,
    hall_speed_inst_kmh: Number.isFinite(j.hall_speed_inst_kmh) ? j.hall_speed_inst_kmh : null,
    hall_edges_total: Number.isFinite(j.hall_edges_total) ? j.hall_edges_total : null,
    hall_last_period_us: Number.isFinite(j.hall_last_period_us) ? j.hall_last_period_us : null,
    translation_cm: Number.isFinite(j.translation_cm) ? j.translation_cm : null,
    translation_avg_speed_mps: Number.isFinite(j.translation_avg_speed_mps) ? j.translation_avg_speed_mps : null,
    bat_v: j.bat_v_valid ? j.bat_v : null,
    bat_pct: j.bat_pct_valid ? j.bat_pct : null
  };

  logRows.push(row);
  updateLogUi();
}

function flashBtn(id, ok) {
  const btn = document.getElementById(id);
  btn.classList.add(ok ? 'btn-ok' : 'btn-err');
  setTimeout(() => btn.classList.remove('btn-ok', 'btn-err'), 1000);
}

async function callJson(url, buttonId=null) {
  try {
    const r = await fetch(url, { cache: 'no-store' });
    const j = await r.json();
    if (buttonId) flashBtn(buttonId, !!j.ok);
    return j;
  } catch (e) {
    if (buttonId) flashBtn(buttonId, false);
    throw e;
  }
}

document.getElementById('btnClear').addEventListener('click', () => {
  clearChart(cV);
  clearChart(cI);
  clearChart(cTrans);
  clearChart(cP);
});

document.getElementById('btnPause').addEventListener('click', () => {
  paused = !paused;
  document.getElementById('btnPause').textContent = paused ? 'Resume' : 'Pause';
  if (!paused) tick();
});

document.getElementById('btnStartLog').addEventListener('click', () => startLogging('manual'));
document.getElementById('btnStopLog').addEventListener('click', () => stopLogging());
document.getElementById('btnExportLog').addEventListener('click', () => exportCsv());
document.getElementById('btnClearLog').addEventListener('click', () => clearLog());

document.getElementById('btnTftToggle').addEventListener('click', async () => {
  const desired = !(lastData && lastData.tft_user_enabled);
  const j = await callJson(`/tft?enable=${desired ? 1 : 0}`, 'btnTftToggle');
  if (j) updateTftUi(j);
});

document.getElementById('btnZero').addEventListener('click', async () => {
  await callJson('/zero', 'btnZero');
});

document.getElementById('pollSel').addEventListener('change', (e) => {
  pollMs = parseInt(e.target.value || '10', 10);
});

document.getElementById('historySel').addEventListener('change', (e) => {
  historyWindowSec = parseInt(e.target.value || '60', 10);
  [cV, cI, cTrans, cP].forEach(chart => {
    trimChartByTime(chart);
    chart.update('none');
  });
  updatePowerSummary();
});

document.getElementById('rload').addEventListener('input', () => dirtyLoad = true);
document.getElementById('rshunt').addEventListener('input', () => dirtyShunt = true);
document.getElementById('modeSel').addEventListener('change', () => dirtyMode = true);

document.getElementById('btnSetLoad').addEventListener('click', async () => {
  const v = parseFloat(document.getElementById('rload').value);
  if (!isFinite(v) || v <= 0) { flashBtn('btnSetLoad', false); return; }
  await callJson(`/config?load=${encodeURIComponent(v.toFixed(3))}`, 'btnSetLoad');
  dirtyLoad = false;
});

document.getElementById('btnSetShunt').addEventListener('click', async () => {
  const v = parseFloat(document.getElementById('rshunt').value);
  if (!isFinite(v) || v <= 0) { flashBtn('btnSetShunt', false); return; }
  await callJson(`/config?shunt=${encodeURIComponent(v.toFixed(4))}`, 'btnSetShunt');
  dirtyShunt = false;
});

document.getElementById('btnSetMode').addEventListener('click', async () => {
  const m = document.getElementById('modeSel').value;
  await callJson(`/config?mode=${encodeURIComponent(m)}`, 'btnSetMode');
  dirtyMode = false;
});

document.getElementById('btnStartExp').addEventListener('click', async () => {
  const runId = document.getElementById('runId').value.trim();
  const amp = document.getElementById('ampCmd').value.trim();
  const period = document.getElementById('periodCmd').value.trim();
  const repeat = document.getElementById('repeatIdx').value.trim();
  const qs = new URLSearchParams();
  if (runId) qs.set('run_id', runId);
  if (amp) qs.set('amp', amp);
  if (period) qs.set('period', period);
  if (repeat) qs.set('repeat_idx', repeat);
  await callJson(`/experiment/start?${qs.toString()}`, 'btnStartExp');
});

document.getElementById('btnStopExp').addEventListener('click', async () => {
  await callJson('/experiment/stop', 'btnStopExp');
});

function updateExperimentUi(j) {
  setText('run_id_read', j.run_id || '—');
  setText('amp_read', fmtMaybe(j.amplitude_cmd_m, 3, ' m'));
  setText('period_read', fmtMaybe(j.period_cmd_s, 3, ' s'));
  setText('repeat_read', (Number.isFinite(j.repeat_idx) && j.repeat_idx >= 0) ? String(j.repeat_idx) : '—');
  setText('exp_state', j.experiment_active ? 'active' : 'inactive');
}

function handleExperimentAutoFollow(j) {
  if (j.experiment_active && !expAutoFollowArmed) {
    expAutoFollowArmed = true;
    if (!logging) startLogging('experiment');
  }
  if (!j.experiment_active && expAutoFollowArmed) {
    expAutoFollowArmed = false;
    if (logging && loggingSource === 'experiment') stopLogging();
  }
}

async function tick() {
  if (paused) return;

  try {
    const r = await fetch('/data', { cache: 'no-store' });
    const j = await r.json();
    lastData = j;

    setText('mode', j.mode);
    setText('bat', j.bat_v_valid ? `${j.bat_v.toFixed(3)} V${j.bat_pct_valid ? `  (${j.bat_pct.toFixed(1)}%)` : ''}` : '—');
    setText('rload_read', `${j.rload.toFixed(2)} Ω`);
    setText('rshunt_read', `${j.rshunt.toFixed(3)} Ω`);

    const inpL = document.getElementById('rload');
    if (!dirtyLoad && document.activeElement !== inpL) inpL.value = j.rload.toFixed(2);

    const inpS = document.getElementById('rshunt');
    if (!dirtyShunt && document.activeElement !== inpS) inpS.value = j.rshunt.toFixed(3);

    const selM = document.getElementById('modeSel');
    if (!dirtyMode && document.activeElement !== selM) selM.value = j.mode;

    updateExperimentUi(j);
    updateTftUi(j);
    handleExperimentAutoFollow(j);

    const t = (j.t_ms / 1000).toFixed(2);
    pushPoint(cV, j.t_ms, t, [j.vgen_inst, j.vgen_rms, j.vgen_pk, j.vrect, j.vshunt]);
    pushPoint(cI, j.t_ms, t, [j.ishunt, j.iest]);
    pushPoint(cTrans, j.t_ms, t, [j.translation_cm]);
    setText('trans_avg_speed', Number.isFinite(j.translation_avg_speed_mps) ? `${j.translation_avg_speed_mps.toFixed(3)} m/s` : '—');
    pushPoint(cP, j.t_ms, t, [j.p_rect, j.p_bypass]);
    updatePowerSummary();

    captureLogRow(j);

    if (logging) {
      const now = Date.now();
      if ((now - lastLoggingHeartbeatMs) >= LOGGING_HEARTBEAT_MS) {
        notifyDeviceLoggingState(true);
      }
    }
  } catch (e) {
    console.log(e);
  }

  setTimeout(tick, pollMs);
}

updateLogUi();
updatePowerSummary();
tick();
</script>
</body>
</html>
)HTML";

// ============================
// HTTP handlers
// ============================
static void handleRoot() {
  server.send_P(200, "text/html", INDEX_HTML);
}

static void handleData() {
  refreshHallNow();
  snapshotHallCounters();
  applyTftState();

  const bool bat_v_valid   = hasFinite(R.bat_v);
  const bool bat_pct_valid = hasFinite(R.bat_pct);
  const bool device_logging_active = isDeviceLoggingActive();
  const bool tft_effective_enabled = currentTftEffectiveEnabled();

  const float amp_json = hasFinite(g_exp.amplitude_cmd_m) ? g_exp.amplitude_cmd_m : -1.0f;
  const float period_json = hasFinite(g_exp.period_cmd_s) ? g_exp.period_cmd_s : -1.0f;
  const int repeat_json = (g_exp.repeat_idx >= 0) ? g_exp.repeat_idx : -1;

  char buf[2400];
  int n = snprintf(
    buf, sizeof(buf),
    "{"
      "\"t_ms\":%lu,"
      "\"mode\":\"%s\","
      "\"experiment_active\":%d,"
      "\"run_id\":\"%s\","
      "\"amplitude_cmd_m\":%.6f,"
      "\"period_cmd_s\":%.6f,"
      "\"repeat_idx\":%d,"
      "\"bat_v_valid\":%d,"
      "\"bat_pct_valid\":%d,"
      "\"bat_v\":%.4f,"
      "\"bat_pct\":%.2f,"
      "\"vgen_inst\":%.4f,"
      "\"vgen_rms\":%.4f,"
      "\"vgen_pk\":%.4f,"
      "\"vrect\":%.4f,"
      "\"vshunt\":%.4f,"
      "\"ishunt\":%.4f,"
      "\"iest\":%.4f,"
      "\"p_rect\":%.4f,"
      "\"p_bypass\":%.4f,"
      "\"hall_raw\":%d,"
      "\"hall_active\":%d,"
      "\"hall_edges_total\":%lu,"
      "\"hall_last_period_us\":%lu,"
      "\"hall_freq_hz\":%.4f,"
      "\"hall_speed_mps\":%.6f,"
      "\"hall_speed_kmh\":%.6f,"
      "\"hall_speed_inst_mps\":%.6f,"
      "\"hall_speed_inst_kmh\":%.6f,"
      "\"rload\":%.4f,"
      "\"rshunt\":%.4f,"
      "\"translation_cm\":%.3f,"
      "\"translation_avg_speed_mps\":%.6f,"
      "\"device_logging_active\":%d,"
      "\"tft_user_enabled\":%d,"
      "\"tft_effective_enabled\":%d"
    "}",
    (unsigned long)R.t_ms,
    R.mode,
    g_exp.active ? 1 : 0,
    g_exp.run_id,
    amp_json,
    period_json,
    repeat_json,
    bat_v_valid ? 1 : 0,
    bat_pct_valid ? 1 : 0,
    safeNum(R.bat_v),
    safeNum(R.bat_pct),
    safeNum(R.vgen_inst),
    safeNum(R.vgen_rms),
    safeNum(R.vgen_pk),
    safeNum(R.vrect),
    safeNum(R.vshunt),
    safeNum(R.ishunt),
    safeNum(R.iest),
    safeNum(R.p_rect),
    safeNum(R.p_bypass),
    R.hall_raw,
    R.hall_active,
    (unsigned long)R.hall_edges_total,
    (unsigned long)R.hall_last_period_us,
    safeNum(R.hall_freq_hz),
    safeNum(R.hall_speed_mps),
    safeNum(R.hall_speed_kmh),
    safeNum(R.hall_speed_inst_mps),
    safeNum(R.hall_speed_inst_kmh),
    safeNum(R.r_load),
    safeNum(R.r_shunt),
    safeNum(R.translation_cm),
    safeNum(R.translation_avg_speed_mps),
    device_logging_active ? 1 : 0,
    g_tft_user_enabled ? 1 : 0,
    tft_effective_enabled ? 1 : 0
  );

  if (n <= 0 || n >= (int)sizeof(buf)) {
    server.send(500, "application/json", "{\"ok\":0}");
    return;
  }

  server.send(200, "application/json", buf);
}

static void handleZero() {
  zeroPosition();
  server.send(200, "application/json", "{\"ok\":1}");
}

static void handleTft() {
  if (server.hasArg("enable")) {
    int v = server.arg("enable").toInt();
    g_tft_user_enabled = (v != 0);
    applyTftState();
  }

  char buf[180];
  snprintf(
    buf, sizeof(buf),
    "{"
      "\"ok\":1,"
      "\"tft_user_enabled\":%d,"
      "\"tft_effective_enabled\":%d,"
      "\"device_logging_active\":%d"
    "}",
    g_tft_user_enabled ? 1 : 0,
    currentTftEffectiveEnabled() ? 1 : 0,
    isDeviceLoggingActive() ? 1 : 0
  );
  server.send(200, "application/json", buf);
}

static void handleLoggingState() {
  if (server.hasArg("active")) {
    int v = server.arg("active").toInt();
    if (v != 0) {
      g_logging_active = true;
      g_logging_last_ping_ms = millis();
    } else {
      g_logging_active = false;
    }
    applyTftState();
  }

  char buf[120];
  snprintf(
    buf, sizeof(buf),
    "{"
      "\"ok\":1,"
      "\"device_logging_active\":%d,"
      "\"tft_effective_enabled\":%d"
    "}",
    isDeviceLoggingActive() ? 1 : 0,
    currentTftEffectiveEnabled() ? 1 : 0
  );
  server.send(200, "application/json", buf);
}

static void handleConfig() {
  bool changed = false;
  bool mode_changed = false;

  if (server.hasArg("load") || server.hasArg("rload")) {
    String s = server.hasArg("load") ? server.arg("load") : server.arg("rload");
    float v = s.toFloat();
    if (isfinite(v) && v > 0.0f && v < 100000.0f) {
      g_r_load_ohm = v;
      changed = true;
    }
  }

  if (server.hasArg("shunt") || server.hasArg("rshunt")) {
    String s = server.hasArg("shunt") ? server.arg("shunt") : server.arg("rshunt");
    float v = s.toFloat();
    if (isfinite(v) && v > 0.0f && v < 1000.0f) {
      g_r_shunt_ohm = v;
      changed = true;
    }
  }

  if (server.hasArg("mode")) {
    String m = server.arg("mode");
    m.toLowerCase();

    ModeSetting newMode = g_mode_setting;
    if (m == "bypass") newMode = ModeSetting::BYPASS;
    else if (m == "rectified") newMode = ModeSetting::RECTIFIED;

    if (newMode != g_mode_setting) {
      g_mode_setting = newMode;
      mode_changed = true;
      changed = true;
    }
  }

  if (mode_changed) resetRectifiedState();
  updateDerivedReadings();

  char buf[260];
  snprintf(
    buf, sizeof(buf),
    "{"
      "\"ok\":1,"
      "\"changed\":%d,"
      "\"mode\":\"%s\","
      "\"rload\":%.4f,"
      "\"rshunt\":%.4f"
    "}",
    changed ? 1 : 0,
    modeSettingStr(g_mode_setting),
    g_r_load_ohm,
    g_r_shunt_ohm
  );
  server.send(200, "application/json", buf);
}

static void handleExperimentStatus() {
  char buf[320];
  int n = snprintf(
    buf, sizeof(buf),
    "{"
      "\"ok\":1,"
      "\"experiment_active\":%d,"
      "\"run_id\":\"%s\","
      "\"amplitude_cmd_m\":%.6f,"
      "\"period_cmd_s\":%.6f,"
      "\"repeat_idx\":%d"
    "}",
    g_exp.active ? 1 : 0,
    g_exp.run_id,
    hasFinite(g_exp.amplitude_cmd_m) ? g_exp.amplitude_cmd_m : -1.0f,
    hasFinite(g_exp.period_cmd_s) ? g_exp.period_cmd_s : -1.0f,
    g_exp.repeat_idx
  );
  if (n <= 0 || n >= (int)sizeof(buf)) {
    server.send(500, "application/json", "{\"ok\":0}");
    return;
  }
  server.send(200, "application/json", buf);
}

static void handleExperimentStart() {
  if (server.hasArg("run_id")) {
    copySanitizedToken(g_exp.run_id, sizeof(g_exp.run_id), server.arg("run_id"));
  }
  if (server.hasArg("amp") || server.hasArg("amplitude") || server.hasArg("amplitude_cmd_m")) {
    String s = server.hasArg("amp") ? server.arg("amp") : (server.hasArg("amplitude") ? server.arg("amplitude") : server.arg("amplitude_cmd_m"));
    const float v = s.toFloat();
    g_exp.amplitude_cmd_m = isfinite(v) ? v : NAN;
  }
  if (server.hasArg("period") || server.hasArg("period_cmd_s")) {
    String s = server.hasArg("period") ? server.arg("period") : server.arg("period_cmd_s");
    const float v = s.toFloat();
    g_exp.period_cmd_s = isfinite(v) ? v : NAN;
  }
  if (server.hasArg("repeat") || server.hasArg("repeat_idx")) {
    String s = server.hasArg("repeat") ? server.arg("repeat") : server.arg("repeat_idx");
    g_exp.repeat_idx = s.toInt();
  }

  ensureExperimentRunId();
  g_exp.active = true;
  g_exp.started_t_ms = millis();
  handleExperimentStatus();
}

static void handleExperimentStop() {
  clearExperimentState();
  server.send(200, "application/json", "{\"ok\":1,\"experiment_active\":0}");
}

// ============================
// Setup / Loop
// ============================
void setup() {
  Serial.begin(115200);
  delay(800);

  initTFT();

  Wire.begin();
  setI2CSlow();

  ads_ok = ads.begin(ADS_ADDR);
  if (!ads_ok) {
    Serial.println("ERROR: ADS1115 not found at 0x48.");
  } else {
    ads.setGain(GAIN_ONE);
    ads.setDataRate(RATE_ADS1115_860SPS);
    Serial.println("ADS1115 OK.");
  }

  lc_ok = lc.begin(&Wire);
  if (!lc_ok) {
    Serial.println("ERROR: LC709203F not found.");
  } else {
    lc.setPackSize(LC709203F_APA_3000MAH);
    lc.setAlarmVoltage(3.3);
    Serial.println("LC709203F OK.");
  }

  setI2CFast();

  pinMode(HALL_PIN, INPUT_PULLUP);
  g_hall_last_level = (uint8_t)gpio_get_level((gpio_num_t)HALL_PIN);
  refreshHallNow();
  attachInterrupt(digitalPinToInterrupt(HALL_PIN), hallIsr, CHANGE);
  Serial.printf("HALL_PIN=%d\n", HALL_PIN);

  Wire1.begin(WIRE1_SDA, WIRE1_SCL);
  Wire1.setClock(400000);
  fxos_ok = fxos.begin(FXOS_ADDR, &Wire1);
  if (fxos_ok) {
    fxos.setAccelRange(ACCEL_RANGE_2G);
    fxos.setSensorMode(HYBRID_MODE);
    fxos.setOutputDataRate(ODR_400HZ);
    Serial.println("FXOS8700 initialized on Wire1 (400 Hz).");
  } else {
    Serial.println("FXOS8700 not found on Wire1. Translation will not work.");
  }

  if (ads_ok) {
    g_ads_step = AdsStep::VGEN_DIFF_01;
    g_ads_conversion_started = false;
    startNextAdsConversion();
  }

  startWiFi();

  server.on("/", handleRoot);
  server.on("/data", handleData);
  server.on("/zero", handleZero);
  server.on("/tft", handleTft);
  server.on("/logging", handleLoggingState);
  server.on("/config", handleConfig);
  server.on("/experiment/status", handleExperimentStatus);
  server.on("/experiment/start", handleExperimentStart);
  server.on("/experiment/stop", handleExperimentStop);
  server.on("/favicon.ico", [](){ server.send(204); });
  server.onNotFound([](){ server.send(404, "text/plain", "Not found"); });
  server.begin();
  Serial.println("HTTP server started.");

  clearExperimentState();
  updateDerivedReadings();
  sampleBattery();
  snapshotHallCounters();

  printUrl();

  const uint32_t now_ms = millis();

  last_url_print_ms = now_ms;
  last_tft_ms = now_ms;
  last_bat_ms = now_ms;
  window_start_ms = now_ms;

  zeroPosition();
  applyTftState();
}

void loop() {
  const uint32_t now_ms = millis();
  R.t_ms = now_ms;

  isDeviceLoggingActive();
  applyTftState();

  refreshHallNow();

  if (fxos_ok) {
    sensors_event_t accel_event, mag_event;
    if (fxos.getEvent(&accel_event, &mag_event)) {
      uint32_t now_us = micros();
      estUpdateMag(mag_event.magnetic.x, mag_event.magnetic.y, mag_event.magnetic.z, now_us);
      estUpdateAccel(accel_event.acceleration.y);
    }
  }

  processPendingHallEdges();
  updatePositionOutput();
  R.translation_cm = est.position_mm * 0.1f;

  serviceAdsNonBlocking();

  if ((uint32_t)(now_ms - last_bat_ms) >= BAT_SAMPLE_MS) {
    last_bat_ms = now_ms;
    sampleBattery();
  }

  if ((uint32_t)(now_ms - window_start_ms) >= RMS_WINDOW_MS) {
    float window_s = (float)(now_ms - window_start_ms) / 1000.0f;
    window_start_ms = now_ms;
    endWindowCompute(window_s);
  }

  server.handleClient();

  if (currentTftEffectiveEnabled() && (uint32_t)(now_ms - last_tft_ms) >= TFT_REFRESH_MS) {
    last_tft_ms = now_ms;
    drawTFTWaveform();
  }

  if ((uint32_t)(now_ms - last_url_print_ms) >= URL_PRINT_MS) {
    last_url_print_ms = now_ms;
    printUrl();
  }
}