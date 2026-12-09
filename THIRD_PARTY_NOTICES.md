# Open source notices

This Mole-branded GUI is an independent macOS desktop application. It is not endorsed by,
affiliated with, or the proprietary Mole for Mac application.

The bundled maintenance, cleanup, uninstall, disk analysis and monitoring engine
is built from **Mole**, Copyright tw93 and the Mole contributors, licensed under
the GNU General Public License version 3. The complete original license is
included as `LICENSE` and `Contents/Resources/Engine/LICENSE` in the application.

- Source: https://github.com/tw93/Mole
- Pinned revision: `2ab192fb59674d12f95b95d46a13b956c50e8b1a`
- Full upstream source in this project: `upstream/Mole/`
- GUI adapters: `Engine/*.sh`, `Engine/analyze_*.go` and `Engine/process-group.c`
- Local build-time fixes: `Engine/patches/*.patch` (read-error reporting and selected-file cleanup hooks; the vendored snapshot is unchanged)
- GUI and process integration: `Sources/`
- Reproducible build instructions: `README.md`

The Mole name and logo belong to their respective owner. The application uses
its own name and original icon. The upstream source and trademark policy are
retained with their original attribution.

Mole's Go helpers include third-party dependencies enumerated and version-pinned
by `upstream/Mole/go.mod` and `upstream/Mole/go.sum`. Their source packages and
licenses are downloaded into `.build/go-mod` during the source build. The build
uses the system macOS frameworks and the Go and Swift standard libraries.

The added application source and adapters are also distributed under GPL-3.0.
When sharing a built application, include the corresponding source package and
the build scripts along with the license and notices.
