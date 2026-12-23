# art2slop

<img width="538" height="378" alt="nermo" src="https://github.com/user-attachments/assets/9c3c5c36-ed5c-4a5b-b0bc-1668138923ca" />

## Pipeline

<img width="320" height="696" alt="nermos" src="https://github.com/user-attachments/assets/201c3987-c155-44d0-b330-dc19066de5fe" />

(_some portions sped up)_

## iOS and Mac Catalyst, Xcode 27

Install [XcodeGen](https://github.com/yonaskolb/xcodegen) either through [Homebrew](https://brew.sh) or [Mint](https://github.com/yonaskolb/mint)

```sh
brew install xcodegen
```

Then, generate the Xcode project and open!

```sh
cd Demos && xcodegen && open art2slop.xcodeproj
```

Choose the **art2slop** scheme and run it on an iOS simulator or My Mac. (Typically you'll have to adjust code signing settings)

The app is offline-first, and in most cases can be offline-only, but see below for server support

## Scala, Play!, Postgres, and Docker compose

From the repository root, start the Play! and Postgres services with [Docker](https://www.docker.com/get-started)

```sh
docker compose up --build --wait app
open -a Safari http://localhost:9000/dashboard
```

You can sign in with username `admin` and password `tvblaster`

### Postgres connection

Connect from Terminal with:

```sh
psql -h localhost -p 5433 -U tv_owner -d tvblaster
```

(the password can be blank in your database client)

## FQA (Frequently Questioned Answers)

Q. Why does the Xcode project take so long to compile?

A. _Likely_ due to (mis)use of some Swift macros, underpinning what's technically not dead code (it pops up a mock Bluetooth® wizard)

## _🇪🇪 Bug Bounty 🇪🇪_

As of 12/22/26, we've discovered some inconsistencies with how [Image Playground](https://developer.apple.com/documentation/imageplayground) treats Pope Urban VI

| Pope | Antipope |
| --- | --- |
| <img width="1136" height="880" alt="pope" src="https://github.com/user-attachments/assets/9c5f8388-22cb-4917-a040-244508c0bcf7" /> | <img width="1136" height="880" alt="antipope" src="https://github.com/user-attachments/assets/ce955818-80b8-4e70-b358-ed227df976ed" /> |


_Recommendations_

1. Declare him the Antipope
1. Declare him l’Antéchrist

## TODO

- [ ] Tamper-Evident Slop Log

## TestFlight?

Do reach out, and we will send you the packet to apply to our Marketing role
