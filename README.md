# art2slop

<img width="538" height="378" alt="nermo" src="https://github.com/user-attachments/assets/9c3c5c36-ed5c-4a5b-b0bc-1668138923ca" />

## Pipeline

<img width="160" height="348" alt="nermos" src="https://github.com/user-attachments/assets/201c3987-c155-44d0-b330-dc19066de5fe" />

(_some portions sped up)_

## _🇪🇪 FDA 510(k) Medical Device Clearances news 🇪🇪_

As we seek funding for the above, or otherwise pivot to selling the app as an “investigational device”/Tricorder® on Indiegogo, our research proceeds

| Diagnosis | Result | Arms | mph
| --- | --- | --- | --- |
| dropsy | <img width="256" height="256" alt="art2slop - 1 - dropsy" src="https://github.com/user-attachments/assets/50184519-1f21-4dc6-8bc6-6a9ec846c3e7" /> | 2 | 4 |
| the grippe | <img width="256" height="256" alt="art2slop - 2 - the grip (sic)" src="https://github.com/user-attachments/assets/1d14dee4-3356-40b4-a99e-a415a5e40f8d" /> | 3 | 4.3 |
| scrofula | <img width="256" height="256" alt="art2slop - 3 - scrofula" src="https://github.com/user-attachments/assets/07061369-012a-457b-ba06-d64c462cff75" /> |  |  |
| the vapors | <img width="256" height="256" alt="art2slop - 4 - the vapors" src="https://github.com/user-attachments/assets/99b6f8c5-7690-40ac-a510-d31601d8d7b1" /> | 2 | 4 |
| jungle rot | <img width="256" height="256" alt="art2slop - 5 - jungle rot" src="https://github.com/user-attachments/assets/d54e34c0-3b74-4ba5-9a6a-4269f751bf19" /> | 2 | 4 |
| dandy fever | <img width="256" height="256" alt="art2slop - 6 - dandy fever" src="https://github.com/user-attachments/assets/14a4e933-9fa5-4884-9cc0-5337a44d90a7" /> | 2 | 4 |
| poor man's gout | <img width="256" height="256" alt="art2slop - 7 - poor man scout (sic)" src="https://github.com/user-attachments/assets/e186121b-765a-4390-b286-2b300454fcfb" /> | 2 | 4 |
| housemaid's knee | <img width="256" height="256" alt="art2slop - 8 - housemaid&#39;s knee" src="https://github.com/user-attachments/assets/41b79477-847a-4c83-ab91-ef8e7dbcf4bc" /> | 2 | 4 |
| climatic poopow | <img width="256" height="256" alt="art2slop - 9 - climatic boobo (sic)" src="https://github.com/user-attachments/assets/e1f633a0-a9ff-4512-b6c2-493b7a996352" /> |  |  |
| the staggers | <img width="256" height="256" alt="art2slop - 12 - the staggers" src="https://github.com/user-attachments/assets/aed39792-9498-4fc7-b40f-7ef59f15c233" /> | 2 | 4 |
| dum-dum fever |  <img width="256" height="256" alt="art2slop - 11 - dum dum fever" src="https://github.com/user-attachments/assets/0af9987f-bb98-428b-bc16-21c87cda5ff8" /> | 2 | 4 |

### _Currently seeking data dredgers with at least Tufts University School of Medicine degrees_

Please reach out via the [following](https://github.com/tlazenka/llm-art2slop/edit/develop/README.md#testflight)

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

A. Likely due to (mis)use of some Swift macros, underpinning what's technically not dead code (it launches a mock Bluetooth® wizard)

## _🇪🇪 Bug Bounty 🇪🇪_

As of 12/22/26, we've discovered some inconsistencies with how [Image Playground](https://developer.apple.com/documentation/imageplayground) treats Pope Urban VI

| Pope | Antipope |
| --- | --- |
| <img width="414" height="311" alt="pope" src="https://github.com/user-attachments/assets/cd86a6cd-b0a5-4a6d-b1e9-80a5dd8a2292" /> | <img width="280" height="311" alt="antipope" src="https://github.com/user-attachments/assets/39347011-c4b1-4146-a946-c5a400c403f2" />  |

_Recommendations_

1. Declare him the Antipope
1. Declare him l’Antéchrist

## TODO

- [ ] Tamper-Evident Slop Log

## TestFlight?

Do reach out, and we will send you the packet to apply to our Marketing role
