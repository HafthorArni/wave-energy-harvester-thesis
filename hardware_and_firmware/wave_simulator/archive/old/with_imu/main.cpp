#include <Arduino.h>
#include <Wire.h>

// The Adafruit breakout defaults to I2C address 0x1F for the FXOS8700
const uint8_t FXOS_ADDR = 0x1F; 

unsigned long lastTime = 0;
const unsigned long interval = 1250; // 1250 microseconds = exactly 800Hz

// Helper function to write directly to the sensor's registers
void writeRegister(uint8_t reg, uint8_t val) {
  Wire.beginTransmission(FXOS_ADDR);
  Wire.write(reg);
  Wire.write(val);
  Wire.endTransmission();
}

void setup() {
  Serial.begin(921600);
  
  // ESP32 standard I2C pins: SDA=21, SCL=22
  Wire.begin(); 
  Wire.setClock(400000); // 400kHz Fast I2C is REQUIRED to move data fast enough
  
  // --- HARDWARE OVERRIDE FOR 800Hz ---
  
  // 1. Put sensor in Standby (Clear ACTIVE bit) to allow setting changes
  writeRegister(0x2A, 0x00);
  
  // 2. Set M_CTRL_REG1 to Magnetometer-Only Mode (m_hms = 0b01)
  writeRegister(0x5B, 0x01);
  
  // 3. Set CTRL_REG1 ODR to 800Hz (dr = 0b000) and set ACTIVE (active = 1)
  writeRegister(0x2A, 0x01);
}

void loop() {
  unsigned long currentTime = micros();

  // Non-blocking timer to hit exactly 800Hz
  if (currentTime - lastTime >= interval) {
    lastTime += interval; // Using += prevents long-term clock drift

    // Point the I2C bus to the start of the Magnetometer data registers (0x33)
    Wire.beginTransmission(FXOS_ADDR);
    Wire.write(0x33);
    Wire.endTransmission(false); // Repeated start for high-speed read
    
    // Request all 6 bytes at once (X_MSB, X_LSB, Y_MSB, Y_LSB, Z_MSB, Z_LSB)
    Wire.requestFrom(FXOS_ADDR, (uint8_t)6);
    
    if (Wire.available() == 6) {
      // Combine the Most Significant and Least Significant Bytes
      int16_t x = (Wire.read() << 8) | Wire.read();
      int16_t y = (Wire.read() << 8) | Wire.read();
      int16_t z = (Wire.read() << 8) | Wire.read();
      
      // Convert raw bits to microTesla (uT). 
      // The FXOS8700 has a fixed sensitivity of 0.1 uT/LSB.
      float x_uT = x * 0.1f;
      float y_uT = y * 0.1f;
      float z_uT = z * 0.1f;

      // Print rapidly to Teleplot
      Serial.print(">MagX:"); Serial.println(x_uT);
      Serial.print(">MagY:"); Serial.println(y_uT);
      Serial.print(">MagZ:"); Serial.println(z_uT);
    }
  }
}

