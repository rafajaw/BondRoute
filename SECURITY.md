# Security

**BondRoute has not been audited by a major auditing firm.** It has been designed with a strong security focus and best practices, and has undergone public adversarial review. The deployed bytecode is immutable — what you verify is what runs.

## Responsible Disclosure

**Reporting:** dm@rafaelwerlang.com

Please include a proof-of-concept or minimal reproduction where applicable.

There is no paid bounty program at this time. Valid reports are credited publicly.

## Known limitations

- **Smart-account signatures must be replay-safe (ERC-7739).** The `ExecuteBondAs` struct signed for `execute_bond_as()` intentionally does not include `user`. An ERC-1271 wallet that validates the bare digest against its owner key, without binding its own address, accepts the same signature for every account that key controls: each such account holding a bond with identical execution data can be made to execute it once, exactly as committed. Wallets implementing ERC-7739 are not affected.
- **Custom signing info must be injective.** An integrator overriding `BondRoute_get_signing_info()` MUST return a `struct_hash` that commits to every byte of `call`. The default implementation signs `keccak256(call)` and is not affected.

## Acknowledgments

- fuddleyu (https://github.com/benelatuit) — EIP-712 signature-binding report, December 2026.
