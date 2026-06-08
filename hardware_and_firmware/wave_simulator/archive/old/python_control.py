import serial
import keyboard
import time

# --- SETUP ---
# CHANGE THIS to match your Arduino Nano's port (e.g., 'COM3' for Windows or '/dev/ttyUSB0' for Mac/Linux)
PORT = 'COM3' 
BAUD = 115200

try:
    ser = serial.Serial(PORT, BAUD)
    print(f"Connected to {PORT}.")
    print("Use LEFT/RIGHT arrows to move. UP/DOWN arrows to change speed. Press ESC to quit.")
except Exception as e:
    print(f"Could not open {PORT}. Is the Arduino IDE Serial Monitor still open?")
    exit()

left_pressed = False
right_pressed = False

while True:
    if keyboard.is_pressed('esc'):
        break

    # --- LEFT ARROW LOGIC ---
    if keyboard.is_pressed('left') and not left_pressed:
        ser.write(b'L') # Send 'Start moving Left'
        left_pressed = True
    elif not keyboard.is_pressed('left') and left_pressed:
        ser.write(b'l') # Send 'Stop moving Left'
        left_pressed = False

    # --- RIGHT ARROW LOGIC ---
    if keyboard.is_pressed('right') and not right_pressed:
        ser.write(b'R') # Send 'Start moving Right'
        right_pressed = True
    elif not keyboard.is_pressed('right') and right_pressed:
        ser.write(b'r') # Send 'Stop moving Right'
        right_pressed = False

    # --- SPEED CONTROL LOGIC ---
    if keyboard.is_pressed('up'):
        ser.write(b'U')
        print("Speed Increased")
        time.sleep(0.15) # Small delay so it doesn't increase too fast
        
    if keyboard.is_pressed('down'):
        ser.write(b'D')
        print("Speed Decreased")
        time.sleep(0.15)

    time.sleep(0.01)

ser.close()