# Notes for App Review

Paste into App Store Connect, under App Review Information, Notes: the first
part for the iPhone and iPad version, the second for the Mac version. No
sign-in is needed: Pai Sho has no accounts.

## iPhone and iPad

Pai Sho connects a person's own devices peer to peer and opens web pages
they serve. It needs a second machine to connect to, so we run one for
review.

1. On a computer, open https://pai-sho.ndyg.cross.stream. It shows a QR
   code: an invitation to the demo machine.
2. In Pai Sho, tap Add peer at the top and scan the code. Allow the camera
   when asked.
3. Type any name, such as "demo", and tap Accept.
4. The demo machine appears with one page, named 127.0.0.1:47831. When it
   shows direct or relayed, tap the page to open it.

An invitation works once, for 5 minutes. The page shows a new one when it
runs out. If Pai Sho says an invitation has expired or was already used,
scan the new one. The camera is only used to scan invitations. Local network
access lets two devices on the same network connect directly.

Pai Sho is also in the share sheet, for photos, files, links and text. It
lists only pages that accept shares, by naming a share target in their web
app manifest. The demo page doesn't, so for the demo machine it says that
none of the ports take shares.

Pai Sho is open source, under the MIT licence:
https://github.com/cablehead/pai-sho

It uses iroh, an open-source networking library by number 0:
https://github.com/n0-computer/iroh. Pai Sho is not an official iroh
project. When two devices can't connect directly, their encrypted traffic
goes through number 0's public relays. Acknowledgements, at the bottom of
the app's peer list, lists each library in the app and its licence.

## Mac

Pai Sho connects a person's own devices peer to peer and opens web pages
they serve. It needs a second machine to connect to, so we run one for
review.

1. Open https://pai-sho.ndyg.cross.stream in a browser and click Copy
   invitation.
2. In Pai Sho, click Add Peer at the top of the window. Paste the invitation
   under "Use an invitation", type any name, such as "demo", and click Add.
3. The demo machine appears in the sidebar with one page, named
   127.0.0.1:47831. When it shows direct or relayed, click the page to open
   it.
4. Pai Sho's icon in the menu bar lists the same page. Its switch stops and
   starts the app's connections.
5. Expose Port, in the sidebar, lets the devices ticked there open a port on
   this Mac while Pai Sho is running.

An invitation works once, for 5 minutes. The page shows a new one when it
runs out. If Pai Sho says an invitation has expired or was already used,
copy the new one. Local network access lets two devices on the same network
connect directly.

The app runs in the App Sandbox. It listens for incoming connections so that
the person's other devices can reach it, and on 127.0.0.1 to open their
pages.

Pai Sho is open source, under the MIT licence:
https://github.com/cablehead/pai-sho

It uses iroh, an open-source networking library by number 0:
https://github.com/n0-computer/iroh. Pai Sho is not an official iroh
project. When two devices can't connect directly, their encrypted traffic
goes through number 0's public relays. Acknowledgements, at the bottom of
the sidebar, lists each library in the app and its licence.
