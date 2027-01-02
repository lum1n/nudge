# 34. The apps reach home over Wired

Servers reach each other over Wired, so a home needs no open port for them. The apps still dialled home's address, which away from home takes a VPN such as Tailscale. Now they can join the network too.

**A device is a member of its own.** An owner, signed in on the device and able to reach home at that moment, presses one button. Home makes an invite for one device, good for ten minutes, and the app joins with it. Each device has its own key and name (`ann-s-iphone-3f2a1c`), so a lost one is taken out alone. Devices are tagged `device` in the network and serve nothing.

**The address stays; only the way there changes.** The app keeps home's address as it was, and the shared Rust client sends whatever is for that origin over Wired. Sign-ins, rooms and caches are kept under the address, so nothing is signed in to again. Requests and live sockets go through one place (`transport.rs`), which every client call uses. The client opens streams itself: nothing listens on the phone for other apps to find.

**No falling back.** Once a device is connected, home is reached only over Wired. Trying the plain address too would send a token, over HTTP, to whatever holds that address on someone else's network. Wired finds the direct way at home by itself. Disconnecting goes back to the address, and works without home.

**It sleeps when the app does.** The node starts at the first request and closes a minute after the last stream ends, so it costs no battery in the background, where pushes do the work. Back after 20 seconds or more, the app connects anew, since a phone that slept or changed networks is on a dead connection.

What this doesn't do:

- The web UI can't join: browsers have no UDP sockets. Away from home it needs a public address or a VPN.
- A device is in one network, and only a server's owners can put one there. Other players still need home's address.
- The first time, the device has to reach home some other way, as on its own network.
- It takes a server with a public address in the network, for its relay. Traffic goes through it when no direct way is found, encrypted end to end.
