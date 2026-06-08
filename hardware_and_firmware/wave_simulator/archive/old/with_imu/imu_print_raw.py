import time
import struct
from smbus2 import SMBus, i2c_msg

# The Adafruit breakout defaults to I2C address 0x1F for the FXOS8700
FXOS_ADDR = 0x1F

# Registers
CTRL_REG1 = 0x2A
M_CTRL_REG1 = 0x5B
M_OUT_X_MSB = 0x33

INTERVAL = 0.00125  # 1.25ms = 800Hz

def write_register(bus, reg, val):
    bus.write_byte_data(FXOS_ADDR, reg, val)

def main():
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

    print("FXOS8700 Magnetometer initialized at 800Hz. Printing raw MagX...")
    
    last_time = time.perf_counter()

    try:
        while True:
            current_time = time.perf_counter()

            # Non-blocking timer to hit exactly 800Hz
            if current_time - last_time >= INTERVAL:
                last_time += INTERVAL

                # Read 6 bytes starting from M_OUT_X_MSB (0x33)
                data = bus.read_i2c_block_data(FXOS_ADDR, M_OUT_X_MSB, 6)
                
                if len(data) == 6:
                    # Combine bytes (MSB first)
                    # >h: Big-endian signed short (2 bytes)
                    x = struct.unpack('>h', bytes(data[0:2]))[0]
                    
                    # Convert raw bits to microTesla (uT). 
                    x_uT = x * 0.1

                    print(f">MagX:{x_uT:.2f}")

    except KeyboardInterrupt:
        print("\nStopping...")
    finally:
        bus.close()

if __name__ == "__main__":
    main()
