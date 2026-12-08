# Privacy & safety design

| Rule from the assignment | How it is enforced |
|---|---|
| Local AI only, no paid/cloud AI | Vision, Core ML, Speech (`requiresOnDeviceRecognition = true`; voice input is disabled if on-device recognition is unavailable) and a local intent engine. No AI API keys exist in the code. |
| Persistent encrypted memory | Every SQLite record is AES-256-GCM encrypted (`Vault`); media files are encrypted individually; key in Keychain `AfterFirstUnlockThisDeviceOnly`; files use iOS Data Protection and are excluded from backups. |
| No Find My / Family Sharing / phone GPS tracking / wearables | No such APIs are linked. Location appears only from **voluntary check-ins**. CoreLocation is used only for the owner's *own* optional check-in. |
| Never infer movement between check-ins | The map shows the last shared point with its timestamp and method; statuses age to *Information outdated*. No interpolation code exists. |
| No public cameras for identification/tracking | Public feeds are pixelated (faces) before display; no embedding/recognition code path accepts camera frames. Face Memory and Live Cameras share no data. |
| No identification of strangers | Faces are only assigned manually. Verification is strictly 1:1 against a chosen enrolled profile with active consent. There is no 1:N search function. |
| Consent management | Consent ledger per person and scope (enrollment, station verification, check-in sharing, photo archive); revoking enrollment deletes templates immediately; owner-for-deceased consent can never cover a living person. |
| Deletion controls | Delete per profile, templates only, all biometric data, or everything; database is VACUUMed after biometric deletion. |
| Living relatives in research | Online searches never run for living or unknown-status people; addresses/residences/census categories are blocked; GEDCOM exports privatize living people by default; WikiTree results for living/private profiles are discarded. |
| Never invent records or celebrity links | Research results are *proposals* with confidence estimates (capped at 97 %), supporting & conflicting evidence and source URLs; nothing enters the tree without approval; approved proposals only fill **missing** facts. Famous-relative output is labelled "research leads", `isConfirmedConnection` is hard-coded `false`. |
| Respect site terms | WikiTree, Internet Archive and Library of Congress are queried through their public APIs; FamilySearch, Find a Grave, NARA, UK National Archives and Ancestry are only opened in the browser. |
| Satellites | Each layer states its real resolution (250 m – 2 km) and that it is not live video and cannot show people. |
| Simulation | Synthetic agents named `SIM-…` in a fictional area with a permanent on-screen disclaimer. |

## Tree connection finder ("How am I related to…?")

JARVIS can find how you and a living relative are related by researching **both family lines upward** until they meet at a common ancestor.

- The living relative is **never searched online**. You enter only what they shared with you (parents, grandparents, a GEDCOM file, or a DNA match), and you confirm that they shared it.
- Only **deceased** ancestors are looked up, in public WikiTree profiles. Profiles marked living or private (privacy below 50) are skipped.
- A match is accepted only when the evidence score is at least 72%, nothing conflicts, and no other candidate scores almost as high. Otherwise JARVIS stops and lists questions to ask your relative.
- Everything found goes into a **hypothesis copy** of your tree. Nothing is added to your real tree until you review the evidence chain (each record has its confidence and a source link) and tap **Approve & merge trees**.
