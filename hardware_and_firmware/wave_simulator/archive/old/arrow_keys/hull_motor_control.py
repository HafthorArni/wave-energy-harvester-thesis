import time
import sys
import os
import json
import argparse
import lgpio
from rpi_hardware_pwm import HardwarePWM

# ========================= SETTINGS =========================
# Default Motor Settings
PWM_CHANNEL = 0
PWM_FREQ = 31000
EN_PIN = 23
PWM_NEUTRAL = 50.0  # 50% duty (127/255)

PWM_UP_VAL = (92 / 255.0) * 100.0   
PWM_DOWN_VAL = (120 / 255.0) * 100.0   
PWM_RAMP_STEP = 0.5 # Duty cycle % change per loop (smoothing)

# Hall Sensor Settings
MAG_PIN = 21

# Distance Settings
SENSOR_DISTANCE_M = 0.0523
TARGET_HEIGHT_M = 1.0

# ========================= STATE =========================
current_height_m = 0.0
is_moving_up = True
running = True
current_pwm_duty = PWM_NEUTRAL

def safe_print(msg):
    sys.stdout.write("\r" + str(msg) + "\n")
    sys.stdout.flush()

def ramp_toward(current, target, step):
    if current < target:
        return min(current + step, target)
    elif current > target:
        return max(current - step, target)
    return current

def main():
    global current_height_m, is_moving_up, running, current_pwm_duty, PWM_UP_VAL, PWM_DOWN_VAL

    parser = argparse.ArgumentParser(description="Hull Motor Control with configurable PWM")
    parser.add_argument("--device", type=str, help="Device type (e.g., coil)")
    parser.add_argument("--speed", type=str, help="Target speed (e.g., 0.2)")
    args = parser.parse_args()

    if not args.device or not args.speed:
        print("CRITICAL ERROR: --device and --speed MUST be provided.")
        parser.print_help()
        sys.exit(1)

    # Load configuration
    config_path = os.path.join(os.path.dirname(__file__), "..", "motor_config.json")
    if not os.path.exists(config_path):
        config_path = "motor_config.json"
        
    if not os.path.exists(config_path):
        print(f"CRITICAL ERROR: {config_path} not found!")
        sys.exit(1)

    try:
        with open(config_path, "r") as f:
            config = json.load(f)
        
        if args.device not in config:
            print(f"CRITICAL ERROR: Device '{args.device}' not found in config.")
            print("Available devices:")
            for dev in config.keys():
                print(f"  - {dev}")
            sys.exit(1)
            
        if args.speed not in config[args.device]:
            print(f"CRITICAL ERROR: Speed '{args.speed}' not found for device '{args.device}'.")
            print(f"Available speeds for {args.device}:")
            for spd in config[args.device].keys():
                print(f"  - {spd}")
            sys.exit(1)

        device_config = config[args.device][args.speed]
        up_pwm = device_config["up"]
        down_pwm = device_config["down"]
        
        PWM_UP_VAL = (up_pwm / 255.0) * 100.0
        PWM_DOWN_VAL = (down_pwm / 255.0) * 100.0
        safe_print(f"Loaded config for {args.device} at speed {args.speed}: UP={up_pwm}, DOWN={down_pwm}")

    except Exception as e:
        print(f"CRITICAL ERROR during config load: {e}")
        sys.exit(1)

    # Initialize Hardware PWM
    pwm = HardwarePWM(pwm_channel=PWM_CHANNEL, hz=PWM_FREQ)
    pwm.start(PWM_NEUTRAL)

    # Initialize GPIO (Enable Pin)
    h = lgpio.gpiochip_open(0)
    lgpio.gpio_claim_output(h, EN_PIN)
    lgpio.gpio_claim_input(h, MAG_PIN)

    lgpio.gpio_write(h, EN_PIN, 1)
    safe_print(f"Starting Wave (Hall Sensor): 0.0m -> {TARGET_HEIGHT_M}m")
    
    last_motor_update = time.perf_counter()
    
    # Hall Sensor state
    last_state = lgpio.gpio_read(h, MAG_PIN)
    last_change_time = time.perf_counter()
    MIN_TICK_TIME = 0.030  # Debounce
    
    try:
        while running:
            current_time = time.perf_counter()
            
            # --- MOTOR CONTROL LOOP (~100Hz) ---
            if current_time - last_motor_update > 0.01:
                target_pwm = PWM_UP_VAL if is_moving_up else PWM_DOWN_VAL
                current_pwm_duty = ramp_toward(current_pwm_duty, target_pwm, PWM_RAMP_STEP)
                pwm.change_duty_cycle(current_pwm_duty)
                last_motor_update = current_time

            # --- HALL SENSOR LOOP (High Speed) ---
            state = lgpio.gpio_read(h, MAG_PIN)
            if state != last_state:
                time_diff = current_time - last_change_time
                
                if time_diff < MIN_TICK_TIME:
                    last_state = state
                    continue

                if last_state is not None:
                    last_change_time = current_time
                    speed_mps = SENSOR_DISTANCE_M / time_diff if time_diff > 0 else 0.0

                    # Convert duty cycle back to 0-255 range for printing
                    pwm_print_val = (current_pwm_duty / 100.0) * 255.0

                    # Update Height based on intended direction
                    if is_moving_up:
                        current_height_m += SENSOR_DISTANCE_M
                        
                        safe_print(f"Tick UP   | H: {current_height_m:06.4f}m | Spd: {speed_mps:04.2f} m/s | PWM: {pwm_print_val:.0f}")
                        
                        if current_height_m >= TARGET_HEIGHT_M:
                            is_moving_up = False
                            safe_print(f"\n[TARGET] Reached {TARGET_HEIGHT_M}m. Switching to DOWN. (Make PWM lower for slower speed, higher for higher speed)")
                    else:
                        current_height_m -= SENSOR_DISTANCE_M
                        
                        safe_print(f"Tick DOWN | H: {current_height_m:06.4f}m | Spd: {speed_mps:04.2f} m/s | PWM: {pwm_print_val:.0f}")
                        
                        if current_height_m <= 0.0:
                            is_moving_up = True
                            safe_print(f"\n[TARGET] Reached 0.0m. Switching to UP. (Make PWM lower for higher speed, higher for lower speed)")
                
                last_state = state
                
            time.sleep(0.001)

    except KeyboardInterrupt:
        safe_print("\nStopping...")
    finally:
        pwm.change_duty_cycle(PWM_NEUTRAL)
        lgpio.gpio_write(h, EN_PIN, 0)
        pwm.stop()
        lgpio.gpiochip_close(h)

if __name__ == "__main__":
    main()

