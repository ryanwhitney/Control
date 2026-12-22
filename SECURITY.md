# Security

Control connects to your Mac over SSH and is intended to work over a local network.

## Login & Password Storage

To connect via SSH, Control asks for credentials of an existing user account on the remote machine. 

For quicker ongoing usage, it offers “one-tap connect” functionality which saves those credentials on device.

When you save your Mac's username and password:
- It's stored securely in your iPhone's Keychain
- It's never written to disk in plain text
- It's never sent anywhere except directly to your Mac for SSH authentication

## SSH Security

Control remembers each Mac's SSH host key the first time you sign in. After that, it checks the key on every connection. If a responding machine's key doesn't match what's saved, Control alerts you and sends nothing.

## Permissions

Control needs a few permissions to work:
1. Local network access, to find and connect to your Mac
2. Remote Login enabled on the Mac
3. Automation permissions on your Mac for each specific media app
4. For controls requiring deeper permissions, like Keyboard, Accessibility permissions are required.

## Found a Security Issue?

If you find a security issue within Control, please report it by opening a GitHub issue with [SECURITY] in the title or contacting the support address at https://rw.is/control

