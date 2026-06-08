#include <Arduino.h>

/*
  ZeroLAG motor driver control
  PlatformIO / Arduino

  Controls over Serial:
    Up arrow / w     = increase speed
    Down arrow / s   = decrease speed
    Left arrow / a   = reverse
    Right arrow / d  = forward
    Space            = toggle run / stop
    b                = brake / hold
    x                = disable / emergency stop
    ?                = print status

  Status output:
    - Motor state
    - Direction
    - Speed step
    - Motor Command (%)

  Motor states:
    RUNNING  = normal motion command
    BRAKING  = EN kept HIGH, PWM held at neutral
    DISABLED = EN LOW, no active drive

  IMPORTANT:
    - BRAKING may help hold position, but this is NOT true closed-loop position holding.
    - Whether it holds your load depends on the motor, gearbox, and load.
    - Test carefully with your real mechanism.
*/

// ========================= USER SETTINGS =========================

// Pin assignment
constexpr uint8_t PWM_PIN = 9;
constexpr uint8_t EN_PIN  = 7;

// PWM center (50% duty)
constexpr int PWM_NEUTRAL = 128;

// Hard cap for max motor command.
// 10/10 speed corresponds to this max command.
constexpr float MAX_MOTOR_COMMAND_PERCENT = 50.0f;

// Minimum motor command at speed 1/10
constexpr float MIN_MOTOR_COMMAND_PERCENT = 5.0f;

// Speed control
constexpr int MAX_SPEED_LEVEL = 10;
constexpr int SPEED_STEP = 1;

// Ramp behavior
constexpr unsigned long CONTROL_UPDATE_MS = 10;
constexpr int PWM_RAMP_STEP = 1;

// Safe direction change
constexpr unsigned long DIRECTION_NEUTRAL_MS = 250;

// Raise PWM frequency on pin 9/10 for Uno/Nano (Timer1)
constexpr bool USE_HIGHER_PWM_FREQ = true;

// ========================= STATE =========================

enum MotorDirection {
  DIR_FORWARD = 1,
  DIR_REVERSE = -1
};

enum MotorMode {
  MODE_DISABLED = 0,
  MODE_RUNNING,
  MODE_BRAKING
};

int speedLevel = 0;
MotorMode motorMode = MODE_DISABLED;

MotorDirection currentDirection = DIR_FORWARD;
MotorDirection pendingDirection = DIR_FORWARD;

bool waitingForDirectionChange = false;
unsigned long directionChangeStartMs = 0;
unsigned long lastControlUpdateMs = 0;

// Internal ramp state
int currentPwm = PWM_NEUTRAL;

// ========================= DECLARATIONS =========================

void setupPwmFrequency();
void handleSerialInput();
void processEscapeSequence();
void increaseSpeed();
void decreaseSpeed();
void requestDirectionChange(MotorDirection newDirection);
void emergencyStop();
void enterBrakeMode();
void toggleRunStop();
void updateMotorOutput();
int computeTargetPwm();
float pwmToMotorPercent(int pwmValue);
int motorPercentToPwmOffset(float percent);
int rampToward(int currentValue, int targetValue, int stepSize);
float clampPercent(float value);
const char* directionToString(MotorDirection dir);
const char* modeToString(MotorMode mode);
void printStatus();

// ========================= SETUP =========================

void setup() {
  pinMode(PWM_PIN, OUTPUT);
  pinMode(EN_PIN, OUTPUT);

  digitalWrite(EN_PIN, LOW);
  analogWrite(PWM_PIN, PWM_NEUTRAL);

  if (USE_HIGHER_PWM_FREQ) {
    setupPwmFrequency();
  }

  Serial.begin(115200);
  delay(300);

  Serial.println();
  Serial.println(F("ZeroLAG Motor Driver Control"));
  Serial.println(F("Controls:"));
  Serial.println(F("  Up / w    = increase speed"));
  Serial.println(F("  Down / s  = decrease speed"));
  Serial.println(F("  Left / a  = reverse"));
  Serial.println(F("  Right / d = forward"));
  Serial.println(F("  Space     = toggle run / stop"));
  Serial.println(F("  b         = brake / hold"));
  Serial.println(F("  x         = disable / emergency stop"));
  Serial.println(F("  ?         = print status"));
  Serial.println();

  Serial.print(F("Max Motor Command Cap: "));
  Serial.print(MAX_MOTOR_COMMAND_PERCENT, 1);
  Serial.println(F("%"));

  Serial.print(F("Min Motor Command at 1/10: "));
  Serial.print(MIN_MOTOR_COMMAND_PERCENT, 1);
  Serial.println(F("%"));
  Serial.println();

  printStatus();
}

// ========================= LOOP =========================

void loop() {
  handleSerialInput();

  const unsigned long now = millis();
  if (now - lastControlUpdateMs >= CONTROL_UPDATE_MS) {
    lastControlUpdateMs = now;
    updateMotorOutput();
  }
}

// ========================= SERIAL INPUT =========================

void handleSerialInput() {
  while (Serial.available() > 0) {
    const int c = Serial.read();

    if (c == ' ') {
      toggleRunStop();
      continue;
    }

    if (c == 'b' || c == 'B') {
      enterBrakeMode();
      continue;
    }

    if (c == 'x' || c == 'X') {
      emergencyStop();
      continue;
    }

    if (c == 'w' || c == 'W') {
      increaseSpeed();
      continue;
    }

    if (c == 's' || c == 'S') {
      decreaseSpeed();
      continue;
    }

    if (c == 'a' || c == 'A') {
      requestDirectionChange(DIR_REVERSE);
      continue;
    }

    if (c == 'd' || c == 'D') {
      requestDirectionChange(DIR_FORWARD);
      continue;
    }

    if (c == '?') {
      printStatus();
      continue;
    }

    // Arrow keys often arrive as ESC [ A/B/C/D
    if (c == 27) {
      delay(2);
      processEscapeSequence();
      continue;
    }
  }
}

void processEscapeSequence() {
  if (Serial.available() < 2) {
    return;
  }

  const int c1 = Serial.read();
  const int c2 = Serial.read();

  if (c1 != '[') {
    return;
  }

  switch (c2) {
    case 'A': increaseSpeed(); break;                      // Up
    case 'B': decreaseSpeed(); break;                      // Down
    case 'C': requestDirectionChange(DIR_FORWARD); break;  // Right
    case 'D': requestDirectionChange(DIR_REVERSE); break;  // Left
    default: break;
  }
}

// ========================= MODE CONTROL =========================

void toggleRunStop() {
  if (motorMode == MODE_RUNNING) {
    motorMode = MODE_BRAKING;
    waitingForDirectionChange = false;
  } else {
    motorMode = MODE_RUNNING;
  }

  printStatus();
}

void enterBrakeMode() {
  motorMode = MODE_BRAKING;
  waitingForDirectionChange = false;
  printStatus();
}

void emergencyStop() {
  motorMode = MODE_DISABLED;
  waitingForDirectionChange = false;
  currentPwm = PWM_NEUTRAL;

  digitalWrite(EN_PIN, LOW);
  analogWrite(PWM_PIN, PWM_NEUTRAL);

  Serial.println(F("EMERGENCY STOP / DRIVER DISABLED"));
  printStatus();
}

// ========================= CONTROL HELPERS =========================

void increaseSpeed() {
  if (speedLevel < MAX_SPEED_LEVEL) {
    speedLevel += SPEED_STEP;
    if (speedLevel > MAX_SPEED_LEVEL) {
      speedLevel = MAX_SPEED_LEVEL;
    }
    printStatus();
  }
}

void decreaseSpeed() {
  if (speedLevel > 0) {
    speedLevel -= SPEED_STEP;
    if (speedLevel < 0) {
      speedLevel = 0;
    }
    printStatus();
  }
}

void requestDirectionChange(MotorDirection newDirection) {
  if (newDirection == currentDirection && !waitingForDirectionChange) {
    printStatus();
    return;
  }

  // If not actively running, change direction immediately
  if (motorMode != MODE_RUNNING || speedLevel == 0) {
    currentDirection = newDirection;
    waitingForDirectionChange = false;
    printStatus();
    return;
  }

  pendingDirection = newDirection;
  waitingForDirectionChange = true;
  directionChangeStartMs = millis();

  Serial.print(F("Direction change requested -> "));
  Serial.println(directionToString(newDirection));
}

float clampPercent(float value) {
  if (value < 0.0f) return 0.0f;
  if (value > 100.0f) return 100.0f;
  return value;
}

int motorPercentToPwmOffset(float percent) {
  percent = clampPercent(percent);
  return static_cast<int>((percent / 100.0f) * 127.0f + 0.5f);
}

// ========================= MOTOR UPDATE =========================

void updateMotorOutput() {
  const unsigned long now = millis();

  // Fully disabled: no active drive
  if (motorMode == MODE_DISABLED) {
    currentPwm = rampToward(currentPwm, PWM_NEUTRAL, PWM_RAMP_STEP);
    analogWrite(PWM_PIN, currentPwm);

    if (currentPwm == PWM_NEUTRAL) {
      digitalWrite(EN_PIN, LOW);
    } else {
      digitalWrite(EN_PIN, HIGH);
    }
    return;
  }

  // Brake/hold: keep EN high and hold neutral
  if (motorMode == MODE_BRAKING || speedLevel == 0) {
    digitalWrite(EN_PIN, HIGH);
    currentPwm = rampToward(currentPwm, PWM_NEUTRAL, PWM_RAMP_STEP);
    analogWrite(PWM_PIN, currentPwm);
    return;
  }

  // Safe direction switching while running
  if (waitingForDirectionChange) {
    digitalWrite(EN_PIN, HIGH);
    currentPwm = rampToward(currentPwm, PWM_NEUTRAL, PWM_RAMP_STEP);
    analogWrite(PWM_PIN, currentPwm);

    if ((now - directionChangeStartMs >= DIRECTION_NEUTRAL_MS) &&
        (currentPwm == PWM_NEUTRAL)) {
      currentDirection = pendingDirection;
      waitingForDirectionChange = false;
      printStatus();
    }
    return;
  }

  // Normal running
  digitalWrite(EN_PIN, HIGH);

  const int targetPwm = computeTargetPwm();
  currentPwm = rampToward(currentPwm, targetPwm, PWM_RAMP_STEP);
  analogWrite(PWM_PIN, currentPwm);
}

int computeTargetPwm() {
  if (speedLevel <= 0) {
    return PWM_NEUTRAL;
  }

  const float minCmd = clampPercent(MIN_MOTOR_COMMAND_PERCENT);
  const float maxCmd = clampPercent(MAX_MOTOR_COMMAND_PERCENT);

  float commandPercent = 0.0f;

  if (MAX_SPEED_LEVEL <= 1) {
    commandPercent = maxCmd;
  } else {
    commandPercent =
      minCmd +
      (static_cast<float>(speedLevel - 1) * (maxCmd - minCmd) /
       static_cast<float>(MAX_SPEED_LEVEL - 1));
  }

  const int offset = motorPercentToPwmOffset(commandPercent);

  if (currentDirection == DIR_FORWARD) {
    return PWM_NEUTRAL - offset;
  } else {
    return PWM_NEUTRAL + offset;
  }
}

float pwmToMotorPercent(int pwmValue) {
  return (static_cast<float>(abs(pwmValue - PWM_NEUTRAL)) / 127.0f) * 100.0f;
}

int rampToward(int currentValue, int targetValue, int stepSize) {
  if (currentValue < targetValue) {
    currentValue += stepSize;
    if (currentValue > targetValue) {
      currentValue = targetValue;
    }
  } else if (currentValue > targetValue) {
    currentValue -= stepSize;
    if (currentValue < targetValue) {
      currentValue = targetValue;
    }
  }
  return currentValue;
}

// ========================= STATUS =========================

const char* directionToString(MotorDirection dir) {
  return (dir == DIR_FORWARD) ? "FORWARD" : "REVERSE";
}

const char* modeToString(MotorMode mode) {
  switch (mode) {
    case MODE_DISABLED: return "DISABLED";
    case MODE_RUNNING:  return "RUNNING";
    case MODE_BRAKING:  return "BRAKING";
    default:            return "UNKNOWN";
  }
}

void printStatus() {
  int shownPwm = PWM_NEUTRAL;

  if (motorMode == MODE_RUNNING && speedLevel > 0 && !waitingForDirectionChange) {
    shownPwm = computeTargetPwm();
  }

  const float motorPercent = pwmToMotorPercent(shownPwm);

  Serial.print(F("Mode: "));
  Serial.print(modeToString(motorMode));

  Serial.print(F(" | Direction: "));
  Serial.print(directionToString(currentDirection));

  if (waitingForDirectionChange) {
    Serial.print(F(" (switching)"));
  }

  Serial.print(F(" | Speed: "));
  Serial.print(speedLevel);
  Serial.print(F("/"));
  Serial.print(MAX_SPEED_LEVEL);

  Serial.print(F(" | Motor Command: "));
  Serial.print(motorPercent, 1);
  Serial.println(F("%"));
}

// ========================= PWM FREQUENCY =========================

void setupPwmFrequency() {
#if defined(__AVR_ATmega328P__) || defined(__AVR_ATmega168__)
  // Uno/Nano: pin 9 and 10 use Timer1
  // Prescaler = 1 -> about 31 kHz PWM on pins 9/10
  TCCR1B = (TCCR1B & 0b11111000) | 0x01;
#endif
}