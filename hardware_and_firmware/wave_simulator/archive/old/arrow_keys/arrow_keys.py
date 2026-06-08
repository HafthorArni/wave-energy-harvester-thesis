import sys
import time
import threading
import tty
import termios
from enum import Enum
import lgpio
from rpi_hardware_pwm import HardwarePWM

# ========================= USER SETTINGS =========================

PWM_CHANNEL = 0  # Hardware PWM Channel 0 (GPIO 18)
EN_PIN = 23      # Enable pin (GPIO 23)
MAG_PIN = 21     # Magnet reader pin (GPIO 21)

# PWM Settings
PWM_FREQ = 31000         # 31kHz
PWM_NEUTRAL = 50.0       # 50% duty cycle
PWM_MIN_LIMIT = 64
PWM_MAX_LIMIT = 192

CONTROL_UPDATE_S = 0.01  # 10ms
PWM_RAMP_STEP = 0.5      # 0.5% per 10ms update

# ========================= STATE =========================

class MotorMode(Enum):
    DISABLED = 0
    RUNNING = 1
    BRAKING = 2
    WAVE_UP = 3
    WAVE_DOWN = 4

# Global State
manual_pwm = 127
motor_mode = MotorMode.DISABLED
current_pwm = PWM_NEUTRAL
height = 0.0
speed = 0.0
speed_last_update_time = time.time()

# PID Settings for Wave Mode
# WAVE_UP (moving down to 0.0, PWM < 127)
PID_UP_KP = 250.0
PID_UP_KI = 15.0
PID_UP_KD = 80.0

# WAVE_DOWN (moving up to 1.5, PWM > 127)
PID_DOWN_KP = 50.0
PID_DOWN_KI = 30.0  # Lower KI because gravity helps
PID_DOWN_KD = 30.0  # Higher KD to dampen descent

pid_integral = 0.0
pid_prev_error = 0.0
last_pid_print_time = 0.0

# Initialize Hardware PWM
pwm = HardwarePWM(pwm_channel=PWM_CHANNEL, hz=PWM_FREQ)
pwm.start(PWM_NEUTRAL)

# Using 'lgpio' for Raspberry Pi pins
h = lgpio.gpiochip_open(0)
lgpio.gpio_claim_output(h, EN_PIN)
lgpio.gpio_claim_input(h, MAG_PIN)

# ========================= UTILS =========================

def safe_print(msg):
    """Prints a message ensuring it starts at column 0, for raw terminal mode."""
    sys.stdout.write("\r" + str(msg) + "\n")
    sys.stdout.flush()

# ========================= MAGNET READER =========================

def magnet_reader_loop():
    global speed, height, motor_mode, speed_last_update_time, pid_integral
    last_state = None
    last_change_time = time.time()
    
    # Debounce (Ignore ticks faster than ~1.7m/s)
    MIN_TICK_TIME = 0.030 
    
    while True:
        try:
            state = lgpio.gpio_read(h, MAG_PIN)
            if state != last_state:
                current_time = time.time()
                time_diff = current_time - last_change_time
                
                if time_diff < MIN_TICK_TIME:
                    last_state = state
                    continue

                if last_state is not None:
                    last_change_time = current_time
                    speed_last_update_time = current_time
                    
                    calculated_speed = 0.0523 / time_diff
                    
                    # Use actual PWM to determine direction
                    is_actually_pushing_up = (current_pwm > 50.0)

                    if is_actually_pushing_up:
                        speed = calculated_speed
                        height += 0.0523
                    else:
                        speed = -calculated_speed
                        height -= 0.0523
                    
                    # Wave Mode logic
                    if motor_mode == MotorMode.WAVE_UP and height <= 0.0:
                        motor_mode = MotorMode.WAVE_DOWN
                        height = 0.0 # Force alignment
                        pid_integral = 0.0 
                        safe_print("[WAVE] Target reached (0.0m), switching to DOWN")
                    elif motor_mode == MotorMode.WAVE_DOWN and height >= 1.5:
                        motor_mode = MotorMode.WAVE_UP
                        height = 1.5 # Force alignment
                        pid_integral = 0.0
                        safe_print("[WAVE] Target reached (1.5m), switching to UP")
                    elif motor_mode == MotorMode.RUNNING:
                        # Print speed/height in manual mode on state change
                        safe_print(f"[SENSOR] Mode: MANUAL | H: {height:.2f}m | Spd: {speed:+.3f} m/s")

                else:
                    last_change_time = current_time
                    speed_last_update_time = current_time
                    
                last_state = state
            time.sleep(0.001)
        except:
            break

# ========================= MOTOR LOGIC =========================

def ramp_toward(current, target, step):
    if current < target:
        return min(current + step, target)
    elif current > target:
        return max(current - step, target)
    return current

def compute_target_pwm():
    # Enforce 64-192 limits
    val = max(min(manual_pwm, PWM_MAX_LIMIT), PWM_MIN_LIMIT)
    # Map 0-255 to 0.0-100.0 (duty cycle)
    target = (val / 255.0) * 100.0
    return target

def update_motor_output():
    global current_pwm, pid_integral, pid_prev_error, last_pid_print_time
    
    if motor_mode == MotorMode.DISABLED:
        current_pwm = ramp_toward(current_pwm, PWM_NEUTRAL, PWM_RAMP_STEP)
        pwm.change_duty_cycle(current_pwm)
        lgpio.gpio_write(h, EN_PIN, 0 if current_pwm == PWM_NEUTRAL else 1)
        pid_integral = 0.0
        pid_prev_error = 0.0
        return

    lgpio.gpio_write(h, EN_PIN, 1)

    if motor_mode == MotorMode.BRAKING:
        current_pwm = ramp_toward(current_pwm, PWM_NEUTRAL, PWM_RAMP_STEP)
        pid_integral = 0.0
    elif motor_mode in (MotorMode.WAVE_UP, MotorMode.WAVE_DOWN):
        target_speed = -0.2 if motor_mode == MotorMode.WAVE_UP else 0.2
        
        # If magnet hasn't ticked recently, assume stopped
        current_actual_speed = speed
        if (time.time() - speed_last_update_time) > 0.8:
            current_actual_speed = 0.0
            
        error = target_speed - current_actual_speed
        
        # Anti-windup: stop growing if saturated
        if abs(current_pwm - 50.0) < 48.0:
            pid_integral += error * CONTROL_UPDATE_S
        
        pid_integral = max(min(pid_integral, 150.0), -150.0)
        
        derivative = (error - pid_prev_error) / CONTROL_UPDATE_S
        pid_prev_error = error
        
        kp = PID_UP_KP if motor_mode == MotorMode.WAVE_UP else PID_DOWN_KP
        ki = PID_UP_KI if motor_mode == MotorMode.WAVE_UP else PID_DOWN_KI
        kd = PID_UP_KD if motor_mode == MotorMode.WAVE_UP else PID_DOWN_KD
        
        p_out = kp * error
        i_out = ki * pid_integral
        d_out = kd * derivative
        output = p_out + i_out + d_out
        
        # Apply output offset to a directional baseline instead of neutral (127)
        # This skips the motor's deadband.
        baseline_pwm = 114 if motor_mode == MotorMode.WAVE_UP else 140
        pwm_val = baseline_pwm + output
        
        pwm_val = max(min(pwm_val, PWM_MAX_LIMIT), PWM_MIN_LIMIT)
        
        target = (pwm_val / 255.0) * 100.0
        # Smooth ramp toward PID target
        current_pwm = ramp_toward(current_pwm, target, 0.05)
        
        now = time.time()
        if now - last_pid_print_time > 0.1:
            safe_print(f"[PID] Mode: {motor_mode.name} | H: {height:.2f}m | Spd: {current_actual_speed:+.3f} | Err: {error:+.3f} | P:{p_out:+.1f} I:{i_out:+.1f} D:{d_out:+.1f} | Raw PWM: {pwm_val:.0f} | Out: {current_pwm:.1f}%")
            last_pid_print_time = now
            
    else: # Normal Running
        target = compute_target_pwm()
        current_pwm = ramp_toward(current_pwm, target, PWM_RAMP_STEP)
        pid_integral = 0.0
    
    pwm.change_duty_cycle(current_pwm)

# ========================= KEYBOARD INPUT =========================

def getch():
    fd = sys.stdin.fileno()
    old_settings = termios.tcgetattr(fd)
    try:
        tty.setraw(sys.stdin.fileno())
        ch = sys.stdin.read(1)
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old_settings)
    return ch

def handle_input():
    global manual_pwm, motor_mode, height, pid_integral, pid_prev_error
    safe_print("Controls: UP/DOWN (pwm), space (toggle), t (wave), b (brake), x (stop), q (quit)")
    
    def print_pwm_info(action):
        target_pwm = compute_target_pwm()
        safe_print(f"[INPUT] {action}: manual_pwm {manual_pwm}/255 (Target PWM: {target_pwm:.1f}%)")

    while True:
        char = getch()
        
        if char == '\x1b': # Escape sequence
            next1 = getch()
            next2 = getch()
            if next1 == '[':
                if next2 == 'A': # Up Arrow
                    manual_pwm = min(manual_pwm + 1, 255)
                    print_pwm_info("PWM UP")
                elif next2 == 'B': # Down Arrow
                    manual_pwm = max(manual_pwm - 1, 0)
                    print_pwm_info("PWM DOWN")
        elif char == ' ':
            motor_mode = MotorMode.RUNNING if motor_mode != MotorMode.RUNNING else MotorMode.BRAKING
            safe_print(f"[INPUT] Toggle Mode: {motor_mode.name}")
        elif char == 't':
            height = 1.5
            pid_integral = 0.0
            pid_prev_error = 0.0
            motor_mode = MotorMode.WAVE_UP
            safe_print(f"[INPUT] Wave Mode Started (Target 1.5m -> 0.0m at -0.2 m/s)")
        elif char == 'b':
            motor_mode = MotorMode.BRAKING
            safe_print("[INPUT] Mode: BRAKING")
        elif char == 'x':
            motor_mode = MotorMode.DISABLED
            manual_pwm = 127
            safe_print("[INPUT] STOP (Disabled), PWM reset to 127")
        elif char == 'q':
            safe_print("[INPUT] Quitting...")
            break
        elif char == '\x03': # Ctrl+C
            safe_print("[INPUT] Keyboard Interrupt")
            import _thread
            _thread.interrupt_main()
            break

# ========================= MAIN LOOP =========================

if __name__ == "__main__":
    input_thread = threading.Thread(target=handle_input, daemon=True)
    input_thread.start()
    
    magnet_thread = threading.Thread(target=magnet_reader_loop, daemon=True)
    magnet_thread.start()
    
    try:
        while True:
            if not input_thread.is_alive():
                break
            update_motor_output()
            time.sleep(CONTROL_UPDATE_S)
    except KeyboardInterrupt:
        safe_print("Exiting...")
    finally:
        try:
            lgpio.gpio_write(h, EN_PIN, 0)
            pwm.change_duty_cycle(PWM_NEUTRAL)
            time.sleep(0.05)
            pwm.stop()
            lgpio.gpiochip_close(h)
        except Exception as e:
            safe_print(f"Error during cleanup: {e}")
