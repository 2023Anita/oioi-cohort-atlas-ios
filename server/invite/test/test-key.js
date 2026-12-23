// TEST-ONLY Ed25519 key pair (public, committed). Never deploy it: production keys come from
// `python3 tools/invite_codes.py keygen`, and the app refuses this public key in Release builds.
export const TEST_PRIVATE_PKCS8 = "MC4CAQAwBQYDK2VwBCIEIO5BJ+g5+SCGIX9YkMUlk0uKfV6syG3rYYHwpSiMRtMF";
export const TEST_PUBLIC_RAW = "1qQTCWTFh4Tl8S7AJGZYSMUqfFPqhmPThrh7uNLEtpw=";
