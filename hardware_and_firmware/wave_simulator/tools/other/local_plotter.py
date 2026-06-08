import sys
import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation
from collections import deque

# run command: cmd /c 'ssh opti@172.20.10.10 "python3 -u ~/wave-simulator/with_imu/imu_print_raw.py" | python -u local_plotter.py'

# 800Hz * 15 seconds = 12000 data points
BUFFER_SIZE = 12000
y_data = deque([0] * BUFFER_SIZE, maxlen=BUFFER_SIZE)

# Global pause state
is_paused = False

# Set up the plot
fig, ax = plt.subplots(figsize=(12, 6))
line, = ax.plot(y_data, color='black')

# Lock the axes so they don't jitter
ax.set_xlim(0, BUFFER_SIZE)
ax.set_ylim(-1500, 1500)
ax.set_title("Real-Time FXOS8700 [Press SPACEBAR to Pause]")
ax.set_ylabel("MicroTesla (µT)")

# Remove X-axis ticks
ax.set_xticks([]) 

# Draw visual lines for your custom thresholds
ax.axhline(1260, color='red', linestyle='--', label='Sensor 1 (> 1260 µT)')
ax.axhline(-1000, color='blue', linestyle='--', label='Sensor 2 (< -1000 µT)')
ax.legend(loc='upper right')

# --- Key Press Handler ---
def on_key_press(event):
    global is_paused
    if event.key == ' ':  # Spacebar
        is_paused = not is_paused
        if is_paused:
            ax.set_title("Real-Time FXOS8700 [PAUSED - Press SPACEBAR to Resume]")
        else:
            ax.set_title("Real-Time FXOS8700 [Press SPACEBAR to Pause]")
        # Force a redraw to update the title immediately
        fig.canvas.draw_idle()

# Connect the key press event to the figure
fig.canvas.mpl_connect('key_press_event', on_key_press)

def update(frame):
    for _ in range(40): 
        try:
            line_str = sys.stdin.readline()
            
            # If the SSH pipe breaks, close the plot and stop updating
            if not line_str:
                plt.close(fig)
                return line,
            
            if line_str.startswith(">MagX:"):
                val = float(line_str.split(":")[1].strip())
                y_data.append(val)
        except Exception:
            pass 
            
    # ONLY update the visible line if we are not paused
    if not is_paused:
        line.set_ydata(y_data)
        
    return line,

# Update the graph every 30ms using blit for performance
ani = FuncAnimation(fig, update, interval=30, blit=True, cache_frame_data=False)

plt.tight_layout()

# Catch the Ctrl+C interrupt for a clean terminal exit
try:
    plt.show()
except KeyboardInterrupt:
    print("\nPlot closed cleanly.")
    sys.exit(0)