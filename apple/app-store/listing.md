# Pai Sho on the App Store

What goes into App Store Connect. Paste each field as it is.

The iPhone, iPad and Mac apps are one app there, with one bundle ID. The Mac
is a platform added to it. The app information, privacy and export answers
are shared. Each platform has a version page of its own, for the text,
screenshots and review notes.

## App information, shared

- **Name:** Pai Sho
- **Subtitle (30 max):** Your own ports, peer to peer
- **Category:** Developer Tools. Secondary: Utilities.
- **Age rating:** answer "None" or "No" to every question. That gives 4+.
- **Copyright:** 2026 cross.stream
- **Support URL:** https://github.com/cablehead/pai-sho/issues
- **Marketing URL:** https://github.com/cablehead/pai-sho
- **Privacy Policy URL:** https://pai-sho.ndyg.cross.stream/privacy

## The iPhone and iPad page

Screenshots are in `screenshots/`: `iphone-6.9` (1320 x 2868) for the 6.9-inch
iPhone slot and `ipad-13` (2752 x 2064) for the 13-inch iPad slot. Every other
size is scaled from those. `testStoreScreenshots` takes them.

### Promotional text (170 max)

Open web pages served on your own machines from your iPhone or iPad. Peer to
peer, with no account and no open ports.

### What's New in 0.6.0 (4000 max)

- Share photos, files, links and text from other apps to a page on your
  machine. The page has to accept shares, with a web share target.
- Pages are listed by title instead of port number.
- A PDF, picture or other file linked from a page opens in Quick Look, to
  print or save it.
- An invitation that has expired or was already used is refused with a
  message, and you can scan or paste a new one.
- An online machine says if it's connected directly or through a relay.
- Fixed: the app crashed at launch on iOS and iPadOS 17 and 18.
- Fixed: the app used more memory the longer it ran.

### Description (4000 max)

Pai Sho opens web pages served on your own machines: a build dashboard, a
dev server, a home server's admin page.

The machine runs pai-sho, a command-line tool, and makes an invitation. Scan
its QR code with the app and give the machine a name. The pages it shares
are listed under that name by title. Tap one to open it.

Share a photo, a file, a link or text from another app, and Pai Sho sends it
to a page on your machine. The page has to accept shares, with a web share
target. A PDF or picture linked from a page opens in Quick Look, to print or
save it.

Neither side needs an account, a public IP, or an open inbound port. Devices
connect directly when they can, and through a relay when they can't. Traffic
is end-to-end encrypted with QUIC and TLS 1.3. A port is reachable only by
the devices it's granted to.

Pai Sho has no accounts and collects no data.

To set up a Mac or Linux machine:

    brew install cablehead/tap/pai-sho
    pai-sho daemon (leave it running)
    pai-sho invite --qr --expose 8080 (in another terminal)

Pai Sho is open source, under the MIT licence: github.com/cablehead/pai-sho.
It uses iroh, an open-source networking library by number 0 (n0.computer),
with thanks. Pai Sho is not an official iroh project.

### Keywords (100 max)

port forwarding,p2p,tunnel,localhost,dev server,self-hosted,remote,iroh,quic,homelab

## The Mac page

The Mac's first version has no What's New. Screenshots are in
`screenshots/mac`, at 2880 x 1800. The Mac slot also takes 1280 x 800,
1440 x 900 and 2560 x 1600.

The app runs on Macs with Apple silicon, on macOS 14 or later.

### Promotional text (170 max)

Open web pages that run on your other machines, and let the devices you choose
open ports on your Mac. You don't need an account.

### Description (4000 max)

Pai Sho connects your Mac to your other devices. You can open web pages that
run on them, and let them open ports on your Mac.

To connect a device, click Add Peer. One side makes an invitation, and the
other scans its QR code or pastes it. An invitation works once and expires
after 5 minutes.

The sidebar lists each device with the pages it shares. Click a page to open
it in Pai Sho, or right-click it to copy its address for your browser. The
menu bar icon lists the same pages.

To share a port on your Mac, such as a web server on port 8080, click Expose
Port and tick the devices that can open it. They can open it while Pai Sho is
running.

You don't need an account, a public IP address or a change to your router.
Devices connect directly when they can. When they can't, the traffic goes
through a relay server. It is encrypted all the way between your devices, so
the relay can't read it.

Pai Sho collects no data.

On Linux, Windows and servers, use the pai-sho command-line tool. The app and
the tool are open source, under the MIT licence: github.com/cablehead/pai-sho.

Pai Sho is built with iroh, by number 0 (n0.computer), but is not an official
iroh project.

### Keywords (100 max)

port forwarding,p2p,tunnel,localhost,dev server,self-hosted,remote,iroh,quic,homelab

### Sandbox

The Mac app runs in the App Sandbox, with outgoing and incoming network
connections. It has no temporary exceptions, so there's nothing to justify.

## App Privacy

**Data Not Collected.** Nothing leaves the device for us. The app shares its
public key and network addresses with iroh's discovery servers so peers can
find it; that is the app's function and is not linked to the person.

## Export compliance (each build, by hand)

Asked when a build is submitted, with the same answers for the Mac:

- Does your app use encryption? **Yes.**
- Does it qualify for an exemption? Choose the standard-encryption answer
  (encryption limited to standard algorithms, not Apple's).
- France stays off under Pricing and Availability until the ANSSI
  declaration is approved.

## Review notes

See `review-notes.md`. The demo machine is the pai-sho site at
https://pai-sho.ndyg.cross.stream (its source is the pai-sho-site repo).
