// Libreta's MathJax bundle entry (built by build.sh into mathjax-tex-svg.js).
//
// Exposes one global, `LibretaMath`, with a string-in / string-out API so that every JavaScript engine runs it the
// same way (JavaScriptCore on Apple, androidx.javascriptengine on Android):
//
//   LibretaMath.version                      -> "3.2.2"
//   LibretaMath.typeset(tex, display)        -> JSON text {"svg": "<svg …>…</svg>"} or {"error": "<MathJax message>"}
//
// TeX → SVG with the liteAdaptor (no DOM) and fontCache "none": every glyph is an inline <path>, so the SVG is
// self-contained and needs no fonts. TeX errors are thrown (not rendered as red merror boxes) so the caller gets
// MathJax's message; `noerrors` / `noundefined` are left out for the same reason.
import {mathjax} from 'mathjax-full/js/mathjax.js';
import {TeX} from 'mathjax-full/js/input/tex.js';
import {SVG} from 'mathjax-full/js/output/svg.js';
import {liteAdaptor} from 'mathjax-full/js/adaptors/liteAdaptor.js';
import {RegisterHTMLHandler} from 'mathjax-full/js/handlers/html.js';
import 'mathjax-full/js/input/tex/base/BaseConfiguration.js';
import 'mathjax-full/js/input/tex/ams/AmsConfiguration.js';
import 'mathjax-full/js/input/tex/amscd/AmsCdConfiguration.js';
import 'mathjax-full/js/input/tex/bbox/BboxConfiguration.js';
import 'mathjax-full/js/input/tex/boldsymbol/BoldsymbolConfiguration.js';
import 'mathjax-full/js/input/tex/braket/BraketConfiguration.js';
import 'mathjax-full/js/input/tex/cancel/CancelConfiguration.js';
import 'mathjax-full/js/input/tex/cases/CasesConfiguration.js';
import 'mathjax-full/js/input/tex/centernot/CenternotConfiguration.js';
import 'mathjax-full/js/input/tex/color/ColorConfiguration.js';
import 'mathjax-full/js/input/tex/colortbl/ColortblConfiguration.js';
import 'mathjax-full/js/input/tex/empheq/EmpheqConfiguration.js';
import 'mathjax-full/js/input/tex/enclose/EncloseConfiguration.js';
import 'mathjax-full/js/input/tex/extpfeil/ExtpfeilConfiguration.js';
import 'mathjax-full/js/input/tex/gensymb/GensymbConfiguration.js';
import 'mathjax-full/js/input/tex/mathtools/MathtoolsConfiguration.js';
import 'mathjax-full/js/input/tex/mhchem/MhchemConfiguration.js';
import 'mathjax-full/js/input/tex/newcommand/NewcommandConfiguration.js';
import 'mathjax-full/js/input/tex/physics/PhysicsConfiguration.js';
import 'mathjax-full/js/input/tex/upgreek/UpgreekConfiguration.js';
import 'mathjax-full/js/input/tex/verb/VerbConfiguration.js';
import 'mathjax-full/js/input/tex/configmacros/ConfigMacrosConfiguration.js';
import 'mathjax-full/js/input/tex/tagformat/TagFormatConfiguration.js';
import 'mathjax-full/js/input/tex/textcomp/TextcompConfiguration.js';
import 'mathjax-full/js/input/tex/textmacros/TextMacrosConfiguration.js';

const PACKAGES = [
  'base', 'ams', 'amscd', 'bbox', 'boldsymbol', 'braket', 'cancel', 'cases', 'centernot', 'color', 'colortbl',
  'empheq', 'enclose', 'extpfeil', 'gensymb', 'mathtools', 'mhchem', 'newcommand', 'physics', 'upgreek', 'verb',
  'configmacros', 'tagformat', 'textcomp', 'textmacros',
];

const adaptor = liteAdaptor({fontSize: 16});
RegisterHTMLHandler(adaptor);

function makeDocument() {
  const tex = new TeX({
    packages: PACKAGES,
    // Throw TeX errors so the caller gets MathJax's message instead of a red box.
    formatError: (jax, err) => { throw err; },
  });
  const svg = new SVG({fontCache: 'none'});
  return mathjax.document('', {InputJax: tex, OutputJax: svg});
}

let doc = makeDocument();
let uses = 0;

function typeset(tex, display) {
  // \newcommand definitions persist in a document: start from a clean one every time a formula defines macros,
  // and periodically, so the output of a formula never depends on the formulas typeset before it.
  if (uses >= 200 || /\\(re)?newcommand|\\def|\\let|\\newenvironment|\\DeclareMathOperator/.test(String(tex))) {
    doc = makeDocument();
    uses = 0;
  }
  uses++;
  try {
    const node = doc.convert(String(tex), {display: !!display, em: 16, ex: 8, containerWidth: 1280});
    const svg = adaptor.innerHTML(node);
    if (/\\(re)?newcommand|\\def|\\let|\\newenvironment|\\DeclareMathOperator/.test(String(tex))) {
      doc = makeDocument();
      uses = 0;
    }
    return JSON.stringify({svg: svg});
  } catch (err) {
    doc = makeDocument();
    uses = 0;
    const message = (err && (err.message || err.toString())) || 'Error';
    return JSON.stringify({error: String(message)});
  }
}

globalThis.LibretaMath = {version: mathjax.version, typeset: typeset};
