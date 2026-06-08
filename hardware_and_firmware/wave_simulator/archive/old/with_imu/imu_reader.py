import time
import struct
import json
import os
from smbus2 import SMBus, i2c_msg

# The Adafruit breakout defaults to I2C address 0x1F for the FXOS8700
FXOS_ADDR = 0x1F

# Registers
CTRL_REG1 = 0x2A
M_CTRL_REG1 = 0x5B
M_OUT_X_MSB = 0x33

INTERVAL = 0.00125  # 1.25ms = 800Hz
TRIGGER_MARGIN = 30  # Offset from target to trigger detection

def write_register(bus, reg, val):
    bus.write_byte_data(FXOS_ADDR, reg, val)

def main():
    # Load sensor configuration
    config_path = os.path.join(os.path.dirname(__file__), "sensor_config.json")
    try:
        with open(config_path, "r") as f:
            config = json.load(f)
    except Exception as e:
        print(f"Error loading config: {e}")
        return

    # Define the sequence of sensors
    sensor_sequence = []
    for i in range(1, 25):
        sensor_sequence.extend([str(i), f"{i}.25", f"{i}.5", f"{i}.75"])
    current_sensor_idx = 0
    
    # Distance between sensors in meters (5.23 cm = 0.0523 m)
    SENSOR_DISTANCE_M = 0.0523
    QUARTER_STEP_M = SENSOR_DISTANCE_M / 4.0
    current_height_m = 0.0
    
    # Initialize I2C bus (usually 1 on Raspberry Pi)
    try:
        bus = SMBus(1)
    except FileNotFoundError:
        print("Error: I2C bus not found. Ensure I2C is enabled.")
        return

    # --- HARDWARE OVERRIDE FOR 800Hz ---
    
    # 1. Put sensor in Standby (Clear ACTIVE bit) to allow setting changes
    write_register(bus, CTRL_REG1, 0x00)
    
    # 2. Set M_CTRL_REG1 to Magnetometer-Only Mode (m_hms = 0b01)
    write_register(bus, M_CTRL_REG1, 0x01)
    
    # 3. Set CTRL_REG1 ODR to 800Hz (dr = 0b000) and set ACTIVE (active = 1)
    write_register(bus, CTRL_REG1, 0x01)

    print("FXOS8700 Magnetometer initialized at 800Hz")
    print(f"Waiting for sensor {sensor_sequence[current_sensor_idx]}...")
    
    last_time = time.perf_counter()
    last_detection_time = time.perf_counter()

    try:
        while True:
            current_time = time.perf_counter()

            # Non-blocking timer to hit exactly 800Hz
            if current_time - last_time >= INTERVAL:
                # Reset last_time to current if we fell too far behind (e.g. after sleep)
                if current_time - last_time > INTERVAL * 2:
                    last_time = current_time
                else:
                    last_time += INTERVAL

                # Read 6 bytes starting from M_OUT_X_MSB (0x33)
                data = bus.read_i2c_block_data(FXOS_ADDR, M_OUT_X_MSB, 6)
                
                if len(data) == 6:
                    # Combine bytes (MSB first)
                    x = struct.unpack('>h', bytes(data[0:2]))[0]
                    # Convert raw bits to microTesla (uT). 
                    x_uT = x * 0.1

                    # Sequential detection logic
                    target_sensor_id = sensor_sequence[current_sensor_idx]
                    target_threshold = config[target_sensor_id]
                    
                    prev_sensor_id = sensor_sequence[(current_sensor_idx - 1) % len(sensor_sequence)]
                    prev_threshold = config[prev_sensor_id]
                    
                    trigger_threshold = target_threshold
                    is_peak = "." not in target_sensor_id
                    
                    if target_threshold > prev_threshold:
                        # Field is increasing (going UP)
                        if is_peak:
                            trigger_threshold -= TRIGGER_MARGIN
                        is_detected = x_uT > trigger_threshold
                    else:
                        # Field is decreasing (going DOWN)
                        if is_peak:
                            trigger_threshold += TRIGGER_MARGIN
                        is_detected = x_uT < trigger_threshold
                        
                    if is_detected:
                        current_height_m += QUARTER_STEP_M
                        
                        # Calculate speed
                        now = time.perf_counter()
                        time_diff = now - last_detection_time
                        speed_mps = QUARTER_STEP_M / time_diff if time_diff > 0 else 0.0
                        last_detection_time = now
                        
                        sensor_display = str(target_sensor_id)
                        print(f"sensor {sensor_display:5} detected | Height: {current_height_m:06.4f}m | Speed: {speed_mps:04.2f} m/s")
                        current_sensor_idx = (current_sensor_idx + 1) % len(sensor_sequence)

    except KeyboardInterrupt:
        print("\nStopping...")
    finally:
        bus.close()

if __name__ == "__main__":
    main()
