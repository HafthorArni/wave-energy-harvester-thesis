import time
import struct
import json
import os
import sys
from smbus2 import SMBus
from rpi_hardware_pwm import HardwarePWM
import lgpio

# ========================= SETTINGS =========================
# I2C/Sensor Settings
FXOS_ADDR = 0x1F
CTRL_REG1 = 0x2A
M_CTRL_REG1 = 0x5B
M_OUT_X_MSB = 0x33
INTERVAL = 0.00125  # 1.25ms = 800Hz
TRIGGER_MARGIN = 30 # Matching your current calibrated margin

# Motor Settings
PWM_CHANNEL = 0
PWM_FREQ = 31000
EN_PIN = 23
PWM_NEUTRAL = 50.0  # 50% duty (127/255)
# 108/255 = 42.3% duty cycle
PWM_UP_VAL = (108 / 255.0) * 100.0   
# 148/255 = 58.0% duty cycle
PWM_DOWN_VAL = (148 / 255.0) * 100.0 
PWM_RAMP_STEP = 0.5 # Duty cycle % change per loop (approx half second to cross)

# Distance Settings
SENSOR_DISTANCE_M = 0.0523
QUARTER_STEP_M = SENSOR_DISTANCE_M / 4.0
TARGET_HEIGHT_M = 1.0

# ========================= INITIALIZE =========================
# Initialize Hardware PWM
pwm = HardwarePWM(pwm_channel=PWM_CHANNEL, hz=PWM_FREQ)
pwm.start(PWM_NEUTRAL)

# Initialize GPIO (Enable Pin)
h = lgpio.gpiochip_open(0)
lgpio.gpio_claim_output(h, EN_PIN)

def write_register(bus, reg, val):
    bus.write_byte_data(FXOS_ADDR, reg, val)

def main():
    current_height_m = 0.0
    is_moving_up = True
    running = True

    # 1. Load sensor configuration
    config_path = os.path.join(os.path.dirname(__file__), "sensor_config.json")
    try:
        with open(config_path, "r") as f:
            config = json.load(f)
    except Exception as e:
        print(f"Error loading config: {e}")
        return

    # 2. Define the sequence of sensors
    sensor_sequence = []
    for i in range(1, 25):
        sensor_sequence.extend([str(i), f"{i}.25", f"{i}.5", f"{i}.75"])
    current_sensor_idx = 0

    # 3. Initialize I2C bus
    try:
        bus = SMBus(1)
    except FileNotFoundError:
        print("Error: I2C bus not found.")
        return

    # 4. Initialize FXOS8700 at 800Hz
    write_register(bus, CTRL_REG1, 0x00) # Standby
    write_register(bus, M_CTRL_REG1, 0x01) # Mag Only
    write_register(bus, CTRL_REG1, 0x01) # Active + 800Hz
    print("FXOS8700 Magnetometer initialized at 800Hz")

    # Enable Motor
    lgpio.gpio_write(h, EN_PIN, 1)
    print(f"Starting Wave: 0.0m -> {TARGET_HEIGHT_M}m")
    
    last_time = time.perf_counter()
    last_detection_time = time.perf_counter()
    last_motor_update = time.perf_counter()
    
    current_pwm_duty = PWM_NEUTRAL

    def ramp_toward(current, target, step):
        if current < target:
            return min(current + step, target)
        elif current > target:
            return max(current - step, target)
        return current

    try:
        while running:
            current_time = time.perf_counter()
            
            # Motor Control Loop (Independent from 800Hz sensor read, updates roughly every 10ms)
            if current_time - last_motor_update > 0.01:
                target_pwm = PWM_UP_VAL if is_moving_up else PWM_DOWN_VAL
                current_pwm_duty = ramp_toward(current_pwm_duty, target_pwm, PWM_RAMP_STEP)
                pwm.change_duty_cycle(current_pwm_duty)
                last_motor_update = current_time

            # Sensor Loop (800Hz)
            if current_time - last_time >= INTERVAL:
                if current_time - last_time > INTERVAL * 2:
                    last_time = current_time
                else:
                    last_time += INTERVAL

                data = bus.read_i2c_block_data(FXOS_ADDR, M_OUT_X_MSB, 6)
                if len(data) == 6:
                    x = struct.unpack('>h', bytes(data[0:2]))[0]
                    x_uT = x * 0.1

                    target_sensor_id = sensor_sequence[current_sensor_idx]
                    target_threshold = config[target_sensor_id]
                    
                    prev_sensor_id = sensor_sequence[(current_sensor_idx - 1) % len(sensor_sequence)]
                    prev_threshold = config[prev_sensor_id]
                    
                    trigger_threshold = target_threshold
                    is_peak = "." not in target_sensor_id
                    
                    # Directional detection logic
                    if is_moving_up:
                        # Moving forward in sequence
                        if target_threshold > prev_threshold:
                            if is_peak: trigger_threshold -= TRIGGER_MARGIN
                            is_detected = x_uT > trigger_threshold
                        else:
                            if is_peak: trigger_threshold += TRIGGER_MARGIN
                            is_detected = x_uT < trigger_threshold
                    else:
                        # Moving backward in sequence (next logic uses indices differently)
                        # When moving down, 'prev' in height terms is 'next' in sequence terms
                        next_sensor_idx = (current_sensor_idx + 1) % len(sensor_sequence)
                        next_sensor_id = sensor_sequence[next_sensor_idx]
                        next_threshold = config[next_sensor_id]
                        
                        if target_threshold > next_threshold:
                            if is_peak: trigger_threshold -= TRIGGER_MARGIN
                            is_detected = x_uT > trigger_threshold
                        else:
                            if is_peak: trigger_threshold += TRIGGER_MARGIN
                            is_detected = x_uT < trigger_threshold

                    if is_detected:
                        now_det = time.perf_counter()
                        time_diff = now_det - last_detection_time
                        speed_mps = QUARTER_STEP_M / time_diff if time_diff > 0 else 0.0
                        last_detection_time = now_det

                        # Update Height based on movement direction
                        if is_moving_up:
                            current_height_m += QUARTER_STEP_M
                            # Advance forward
                            current_sensor_idx = (current_sensor_idx + 1) % len(sensor_sequence)
                            
                            if current_height_m >= TARGET_HEIGHT_M:
                                is_moving_up = False
                                print(f"\n[TARGET] Reached {TARGET_HEIGHT_M}m. Switching to DOWN.")
                        else:
                            current_height_m -= QUARTER_STEP_M
                            # Advance backward
                            current_sensor_idx = (current_sensor_idx - 1) % len(sensor_sequence)
                            
                            if current_height_m <= 0.0:
                                is_moving_up = True
                                print(f"\n[TARGET] Reached 0.0m. Switching to UP.")

                        sensor_display = str(target_sensor_id)
                        print(f"sensor {sensor_display:5} | H: {current_height_m:06.4f}m | Spd: {speed_mps:04.2f} m/s | Dir: {'UP' if is_moving_up else 'DOWN'}")

    except KeyboardInterrupt:
        print("\nStopping...")
    finally:
        pwm.change_duty_cycle(PWM_NEUTRAL)
        lgpio.gpio_write(h, EN_PIN, 0)
        pwm.stop()
        lgpio.gpiochip_close(h)
        bus.close()

if __name__ == "__main__":
    main()
