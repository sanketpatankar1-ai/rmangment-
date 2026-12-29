# OrderRestro Restaurant Network Mode Guide

OrderRestro supports **Restaurant Network Mode**: one computer (Mac, Windows PC, or Linux server) runs the main OrderRestro server and PostgreSQL database, and all other tills, kitchen displays (KDS), tablets, and staff phones connect to it over your restaurant's local Wi-Fi or Ethernet network.

---

## 1. Architecture & Security

- **Main Server Computer**:
  - **Web App (`:1995`)**: Binds to `0.0.0.0:1995` so other devices on the LAN can reach it.
  - **Backend API (`:4001`)**: Binds locally behind the web app's `/api` and `/socket.io` reverse proxy.
  - **PostgreSQL (`127.0.0.1:55432`)**: Bound strictly to `127.0.0.1`. PostgreSQL is **never** exposed to the LAN or internet.
- **Client Devices** (Windows, macOS, Android, iOS, tablets):
  - Connect to `http://<SERVER-IP>:1995` (e.g., `http://192.168.1.100:1995`).
  - Use the exact same backend, database, authentication cookies, and Socket.IO real-time updates.

---

## 2. Setting Up the Main Server Computer

### On macOS
1. Open **OrderRestro**.
2. On the welcome screen, choose **Start OrderRestro server on this Mac**.
3. Wait for the local database and server to start, then complete restaurant setup (`/signup`).
4. Open **OrderRestro → Server & Network Status…** (`⌘,`) to see your Mac's LAN address (for example `http://192.168.1.100:1995`).

### On Windows 10 / 11
1. Open **Nodedr OrderRestro**.
2. On the welcome screen, choose **Start on this computer**.
3. Wait for the local database and server to initialize, then complete restaurant setup (`/signup`).
4. Open **File → Server & Network Status…** (or right-click the system tray icon → **Server & Network Status…**) to view your PC's LAN address.

> **Important:** In embedded server mode, closing the main window minimizes OrderRestro to the menu bar (macOS) or system tray (Windows) so connected tills and kitchen screens stay online.

---

## 3. Connecting Other Devices

### Other Mac or Windows Computers
1. Install and open **OrderRestro**.
2. Choose **Connect to an existing restaurant server**.
3. Enter the main computer's address, e.g. `http://192.168.1.100:1995` (or just `192.168.1.100`).
4. Click **Test & Connect** to verify `/api/health` is reachable, then log in with your staff account.

### Tablets & Phones (Kitchen Display / Waiter / Billing)
- Open Chrome, Safari, or the OrderRestro Android app on the same Wi-Fi network.
- Navigate to `http://192.168.1.100:1995` (replace with your server's LAN IP).
- Log in. Kitchen updates, order changes, and table statuses synchronize in real time via Socket.IO.

---

## 4. Firewall Configuration

If other devices cannot reach `http://<SERVER-IP>:1995`:

- **macOS**:
  1. Open **System Settings → Network → Firewall**.
  2. Click **Options…** and ensure **OrderRestro** is set to **Allow incoming connections**.
- **Windows 10 / 11**:
  1. Ensure your Wi-Fi / Ethernet network profile is set to **Private** (not Public).
  2. Open **Windows Defender Firewall → Allow an app or feature through Windows Defender Firewall** and allow **OrderRestro** (or TCP port `1995`) on Private networks.

Do **not** configure router port forwarding or expose port `55432` to the public internet.

---

## 5. Handling Dynamic IP Addresses

Home and restaurant routers sometimes reassign local IP addresses after a power outage or router reboot:
1. **Recommended**: In your router's DHCP settings, assign a **DHCP Reservation (Static LAN IP)** to the main restaurant computer's MAC address (e.g., always `192.168.1.100`).
2. **If the IP changes**: Check the new IP in **Server & Network Status…** on the main computer, then on each client choose **File → Change server address…** (Windows) or **OrderRestro → Change Server Address…** (macOS) and enter the new IP.
