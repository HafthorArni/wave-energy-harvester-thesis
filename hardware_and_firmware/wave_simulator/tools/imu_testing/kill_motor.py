#!/usr/bin/env python3
"""
EMERGENCY MOTOR KILL
====================

Standalone script that immediately stops the motor and disables the driver.
Run this from any terminal if the controller is unresponsive.

    sudo python3 kill_motor.py

This script:
    1. Connects to pigpio (fresh connection)
    2. Sets PWM to 50% neutral
    3. Pulls enable pin LOW
    4. Optionally kills any running controller process

It does NOT depend on the controller being alive or responsive.
"""

import sys
import os
import signal
import subprocess

# Hardware pins — must match controller.py
PWM_GPIO    = 18
ENABLE_GPIO = 23
PWM_FREQ    = 31000
PWM_NEUTRAL = 500_000

def kill_motor():
    """Stop the motor using a direct pigpio connection."""
    try:
        import pigpio
    except ImportError:
        print("ERROR: pigpio not installed. Falling back to GPIO shell commands...")
        # Last-ditch: use the gpio command-line utility if available
        os.system("gpio -g mode 23 out && gpio -g write 23 0")
        print("Enable pin forced LOW via gpio utility.")
        return False

    pi = pigpio.pi()
    if not pi.connected:
        print("ERROR: Cannot connect to pigpio daemon.")
        print("Try:  sudo pigpiod  then re-run this script.")
        print("Or physically disconnect power to the motor driver!")
        return False

    # STOP MOTOR
    pi.hardware_PWM(PWM_GPIO, PWM_FREQ, PWM_NEUTRAL)
    pi.write(ENABLE_GPIO, 0)
    pi.stop()

    return True

def kill_controller_processes():
    """Find and kill any running controller or calibration processes."""
    killed = []
    my_pid = os.getpid()

    try:
        # Find python processes running our scripts
        result = subprocess.run(
            ["pgrep", "-f", "controller.py|calibrate.py|calibrate_wheel.py"],
            capture_output=True, text=True
        )
        pids = [int(p) for p in result.stdout.strip().split() if p]

        for pid in pids:
            if pid == my_pid:
                continue
            try:
                os.kill(pid, signal.SIGTERM)
                killed.append(pid)
            except ProcessLookupError:
                pass
            except PermissionError:
                print(f"  Cannot kill PID {pid} — try running with sudo")

    except Exception as e:
        print(f"  Could not search for processes: {e}")

    return killed

def main():
    print()
    print("=" * 50)
    print("  EMERGENCY MOTOR KILL")
    print("=" * 50)
    print()

    # Step 1: Kill the motor hardware
    print("[1] Stopping motor...")
    if kill_motor():
        print("    PWM → neutral (50%)")
        print("    Enable → LOW (disabled)")
        print("    Motor stopped.")
    else:
        print("    WARNING: Could not stop motor via pigpio!")
    print()

    # Step 2: Kill controller processes
    print("[2] Killing controller processes...")
    killed = kill_controller_processes()
    if killed:
        print(f"    Killed PIDs: {killed}")
    else:
        print("    No controller processes found running.")
    print()

    # Step 3: Verify
    print("[3] Verifying motor is stopped...")
    try:
        import pigpio
        pi = pigpio.pi()
        if pi.connected:
            duty = pi.get_PWM_dutycycle(PWM_GPIO) if False else "N/A (hw PWM)"
            enable = pi.read(ENABLE_GPIO)
            pi.stop()
            print(f"    Enable pin state: {enable} ({'DISABLED' if enable == 0 else 'ENABLED!'})")
            if enable != 0:
                print("    WARNING: Enable pin still HIGH — trying again...")
                pi2 = pigpio.pi()
                pi2.write(ENABLE_GPIO, 0)
                pi2.stop()
        else:
            print("    Cannot verify (pigpio not connected)")
    except Exception as e:
        print(f"    Cannot verify: {e}")

    print()
    print("Done. Motor should be stopped.")
    print("If the motor is STILL running, disconnect power immediately!")
    print()

if __name__ == "__main__":
    main()