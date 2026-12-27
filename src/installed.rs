//! Which image a disk was installed from, and which one an offered image
//! installs (#291): two small files with the same format, compared before
//! stormbootx starts an image.
//!
//! ```text
//! \storm\installed   on the installed disk's ESP, finished by the installer
//! \storm\installs    on the offered image's ESP (an installer: Lite's ISO)
//! ```
//!
//! ```text
//! schema  = 1
//! name    = lean
//! version = 0.1.0
//! image   = <sha256 of the disk image that is installed, 64 lowercase hex>
//! ```
//!
//! `#` starts a comment; every key is required once and no other key is
//! allowed. `docs/installed-marker.md` is the contract for installers.
//!
//! **The digest decides, not the version.** Two builds can carry one version
//! (Lite's are all `0.1.0`), and only the same image is certain to have
//! nothing new in it. An `image` of zeros is what a disk image carries before
//! its installer has filled it in, its last step: a disk that still has it
//! was not finished, and it is never the same as anything.
//!
//! **Every doubt is "not the same"**, which starts the offered image, as
//! before #291. A disk is only taken when both files are whole and agree.
//!
//! `core` only, and no `crate::` item, so it is tested on the host:
//!
//! ```text
//! rustc --edition 2021 --test src/installed.rs -o t/installed-test
//! ```

/// On an installed disk's ESP.
pub const INSTALLED: &str = "\\storm\\installed";
/// On the ESP of an image that installs one.
pub const INSTALLS: &str = "\\storm\\installs";

/// The most either file may be.
pub const MAX_BYTES: u32 = 4096;
/// The longest `name` or `version`.
pub const MAX_WORD: usize = 64;

/// One of the two files, parsed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Marker<'a> {
    pub name: &'a str,
    pub version: &'a str,
    /// The image's SHA-256, as the file has it: 64 lowercase hex digits.
    pub image: &'a str,
}

/// Why a file says nothing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    NotText,
    /// A line that is not `key = value`, or a key this schema has not.
    Line,
    Twice(&'static str),
    Missing(&'static str),
    Schema,
    /// `name` or `version`: empty, too long, or not printable ASCII.
    Word(&'static str),
    Digest,
    /// `image` is all zeros: the installer did not finish.
    Unfinished,
}

impl core::fmt::Display for Refusal {
    fn fmt(&self, f: &mut core::fmt::Formatter) -> core::fmt::Result {
        match self {
            Refusal::NotText => f.write_str("it is not text"),
            Refusal::Line => f.write_str("a line is not one of its `key = value` lines"),
            Refusal::Twice(key) => write!(f, "`{key}` is there twice"),
            Refusal::Missing(key) => write!(f, "it has no `{key}`"),
            Refusal::Schema => f.write_str("its schema is not 1"),
            Refusal::Word(key) => write!(f, "its `{key}` is empty, too long or not printable"),
            Refusal::Digest => f.write_str("its image is not 64 lowercase hex digits"),
            Refusal::Unfinished => f.write_str("its image is all zeros: the installation did not finish"),
        }
    }
}

fn once<'a>(slot: &mut Option<&'a str>, key: &'static str, value: &'a str) -> Result<(), Refusal> {
    match slot.replace(value) {
        None => Ok(()),
        Some(_) => Err(Refusal::Twice(key)),
    }
}

fn word<'a>(slot: Option<&'a str>, key: &'static str) -> Result<&'a str, Refusal> {
    let w = slot.ok_or(Refusal::Missing(key))?;
    if w.is_empty() || w.len() > MAX_WORD || !w.bytes().all(|b| (0x20..0x7f).contains(&b)) {
        return Err(Refusal::Word(key));
    }
    Ok(w)
}

/// Parse either file.
pub fn parse(bytes: &[u8]) -> Result<Marker<'_>, Refusal> {
    let text = core::str::from_utf8(bytes).map_err(|_| Refusal::NotText)?;
    let (mut schema, mut name, mut version, mut image) = (None, None, None, None);
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let (key, value) = line.split_once('=').ok_or(Refusal::Line)?;
        let value = value.trim();
        match key.trim() {
            "schema" => once(&mut schema, "schema", value)?,
            "name" => once(&mut name, "name", value)?,
            "version" => once(&mut version, "version", value)?,
            "image" => once(&mut image, "image", value)?,
            _ => return Err(Refusal::Line),
        }
    }
    if schema.ok_or(Refusal::Missing("schema"))? != "1" {
        return Err(Refusal::Schema);
    }
    let (name, version) = (word(name, "name")?, word(version, "version")?);
    let image = image.ok_or(Refusal::Missing("image"))?;
    if image.len() != 64 || !image.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return Err(Refusal::Digest);
    }
    if image.bytes().all(|b| b == b'0') {
        return Err(Refusal::Unfinished);
    }
    Ok(Marker { name, version, image })
}

impl Marker<'_> {
    /// Whether both name the same image: the digest alone.
    pub fn same_image(&self, other: &Marker) -> bool {
        self.image == other.image
    }

    /// The digest's first 12 digits, for the console.
    pub fn short(&self) -> &str {
        &self.image[..12]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const A: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const B: &str = "1123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    fn file(version: &str, image: &str) -> String {
        format!("schema = 1\nname = lean\nversion = {version}\nimage = {image}\n")
    }

    #[test]
    fn lites_file_parses() {
        // The bytes stormcos-lite's tools/disk_layout.py `installed` writes.
        let text = file("0.1.0", A);
        let m = parse(text.as_bytes()).unwrap();
        assert_eq!(m, Marker { name: "lean", version: "0.1.0", image: A });
        assert_eq!(m.short(), "0123456789ab");
    }

    #[test]
    fn the_digest_decides() {
        let (a, b, c) = (file("0.1.0", A), file("0.1.0", B), file("0.2.0", A));
        let of = |t: &'static str| parse(t.as_bytes()).unwrap();
        let (a, b, c) = (of(a.leak()), of(b.leak()), of(c.leak()));
        assert!(a.same_image(&a));
        // Another build of the same version has something new in it.
        assert!(!a.same_image(&b));
        assert!(a.same_image(&c));
    }

    #[test]
    fn an_unfinished_installation_is_nothing() {
        assert_eq!(parse(file("0.1.0", &"0".repeat(64)).as_bytes()), Err(Refusal::Unfinished));
    }

    #[test]
    fn comments_blank_lines_and_crlf() {
        let t = format!("# by an installer\r\nschema=1\r\n\r\nname = a b # c\r\nversion = 2\r\nimage = {A}");
        assert_eq!(parse(t.as_bytes()).unwrap().name, "a b");
    }

    #[test]
    fn every_doubt_is_refused() {
        let bad = |t: &str| parse(t.as_bytes()).unwrap_err();
        assert_eq!(parse(&[0xff, 0xfe]), Err(Refusal::NotText));
        assert_eq!(bad(""), Refusal::Missing("schema"));
        assert_eq!(bad("schema"), Refusal::Line);
        assert_eq!(bad(&format!("{}extra = 1\n", file("1", A))), Refusal::Line);
        assert_eq!(bad(&format!("{}image = {A}\n", file("1", A))), Refusal::Twice("image"));
        assert_eq!(bad(&file("1", A).replace("schema = 1", "schema = 2")), Refusal::Schema);
        assert_eq!(bad(&file("1", A).replace("name = lean\n", "")), Refusal::Missing("name"));
        assert_eq!(bad(&file("", A)), Refusal::Word("version"));
        assert_eq!(bad(&file(&"9".repeat(65), A)), Refusal::Word("version"));
        assert_eq!(bad(&file("1\u{e9}", A)), Refusal::Word("version"));
        assert_eq!(bad(&file("1", &A[1..])), Refusal::Digest);
        assert_eq!(bad(&file("1", &A.to_uppercase())), Refusal::Digest);
        assert_eq!(bad(&file("1", &A.replace('0', "g"))), Refusal::Digest);
        // A torn write: zeros where the file was.
        assert!(parse(&[0u8; 512]).is_err());
    }
}
