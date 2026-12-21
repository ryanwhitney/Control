# Permission screens: copy

Edit anything below, then tell me and I'll put it in the app.

It's written as it reads with only Keyboard turned on. I'll work out the
"Keyboard and Trackpad" and IINA/mpv versions from whatever you write.
`**word**` is bold on screen.


## Why sshd-keygen-wrapper?

Every steps screen below (Steps, Certain apps only, TV, IINA and mpv) has a
link under the first step that names sshd-keygen-wrapper. Tapping it opens a
small sheet with this text. The body is the same text the older permission
help screens already use, so a change here changes those too.

Link:

    Why sshd-keygen-wrapper?

Sheet title:

    Why “sshd-keygen-wrapper”?

Body:

    Control only runs on your phone, so your Mac can’t permission it by name. `sshd-keygen-wrapper` is the built-in macOS process that Control uses to send commands to your Mac, so that’s what needs permissions enabled.


## Choose Apps

Footnote under Continue, beside the orange marker:

    Needs full control of your Mac. Learn more


## Permissions

Button on Keyboard's row after a failed check:

    Set Up

Main button, once everything else has passed:

    Set Up Keyboard


## Why full control

Shown before the steps, and when someone taps "Learn more" on Choose Apps.

Title:

    Some controls require additional permissions to control your Mac

Subtitle:

    Enabling keyboard controls lets Control work like an external keyboard.

Above the quote:

    Your Mac will warn you:

The quote (macOS's own words, so it should stay exact):

    “Your Mac will not be able to keep your data private and secure if you allow this app to override system protections.”

Rows under the quote, one sentence or two each:

    The warning is accurate. macOS only allows full keyboard control with a permission that covers your whole Mac.

    Control uses it only for your key presses. Control is open-source, which means anyone can see and review its code, but you’re still choosing to trust this app with a powerful permission.

    Any other apps that you connect to your Mac through Remote Login can use this permission too.

    If enabled, you can disable the permission at any time in System Settings.

One more row, on "Learn more" only:

    If you don’t want to enable this, you can still use Control with specific apps and system-level volume controls.

Buttons:

    Don’t Use Keyboard
    See Instructions To Enable

Footnote under Continue:

    You can turn on Keyboard later in Manage Apps.


## Steps

Title:

    Enable a System & App Protection Override for Control

Subtitle:

    On your Mac, Control appears as **sshd-keygen-wrapper**. This is the process that any app using Remote Login uses.

Steps:

    1. In **System Settings**, go to **Privacy & Security**, then **System & App Protection Override**.

    2. Click **+**, then choose **sshd-keygen-wrapper**.
       [link: Why sshd-keygen-wrapper?]
       [picture: the + menu]

    3. Click **Override System Protections**.
       Grey line under it: **Choose Apps** won’t work for Keyboard.
       [picture: the dialog]

    4. Read each warning and click **OK**. Then press **Allow System & App Protection Override**. You’ll need to enter your Mac password.

Under the OK button, beside a spinner:

    Waiting for your Mac…


## Certain apps only

For someone who clicked Choose Apps on their Mac instead of Override System
Protections.

Title:

    Additional permissions needed

Subtitle:

    You’ve enabled permissions for certain apps, but Keyboard needs full control instead.

Steps:

    1. In **System Settings**, go to **Privacy & Security**, then **System & App Protection Override**.

    2. Select **sshd-keygen-wrapper**, then click **–**.
       [link: Why sshd-keygen-wrapper?]

    3. Click **+**, then choose **sshd-keygen-wrapper**.

    4. Click **Override System Protections**.
       Grey line under it: **Choose Apps** won’t work for Keyboard.
       [picture: the dialog]

    5. Read each warning and click **OK**. Then press **Allow System & App Protection Override**. You’ll need to enter your Mac password.


## TV

Opens from "How to fix this" when TV can't skip.

Title:

    Allow skipping in TV

Subtitle:

    Control skips in TV by sending arrow key presses, like an external keyboard. This requires additional permissions.

Steps:

    1. In **System Settings**, go to **Privacy & Security**, then **System & App Protection Override**.

    2. Click **+**, then choose **sshd-keygen-wrapper**.
       [link: Why sshd-keygen-wrapper?]

    3. Click **Choose Apps**, then add **TV**.

    4. Next to TV, change **Ask First** to **Always**.
       [picture: TV's row set to Ask First]


## IINA and mpv

Same steps as TV with the app's name. Only the top differs.

Title:

    Enable permissions for IINA

Subtitle:

    Control works with IINA by sending key commands, like an external keyboard. This requires additional permissions.
