
import streamlit as st
import json
import io
import base64
import subprocess
import tempfile

from pathlib import Path
from contextlib import redirect_stdout
from copy import deepcopy

from document_processing.questionnaire_reader import read_questionnaire
from llm.questionnaire_extractor import extract_from_questionnaire

from processing.missing_field_detector import detect_missing_fields
from processing.company_identity import filter_search_results_by_identity
from processing.merge_results import merge_extractions
from processing.relevance_filter import filter_chunks_for_missing_fields

from search.ddgs_search import search_missing_fields

from crawlings.crawl4ai_extractor import crawl_search_results
from crawlings.text_chunker import chunk_crawled_pages

from llm.web_extractor import extract_from_web

from pptx_generation import logo_extractor
from pptx_generation.pptx_generator import generate_presentation


# ============================================================
# 1. PROJECT PATHS
# ============================================================

BASE_DIR = Path(__file__).resolve().parent

OUTPUT_DIR = BASE_DIR / "output"
LOGO_DIR = BASE_DIR / "logo_assets"

TEMPLATE_FILE = (
    BASE_DIR
    / "templates"
    / "company_one_pager_template.pptx"
)

# The existing PPTX generator reads this filename.
PPTX_INPUT_JSON = OUTPUT_DIR / "final_one_pager.json"

# Keep the second filename for compatibility with other modules.
LOGO_INPUT_JSON = OUTPUT_DIR / "final_one_pager.json"

LOGO_OUTPUT_JSON = OUTPUT_DIR / "final_one pager_with_logos.json"

PROVENANCE_FILE = OUTPUT_DIR / "extraction_sources.json"

PPTX_OUTPUT_FILE = OUTPUT_DIR / "one_pager.pptx"

OUTPUT_DIR.mkdir(parents=True, exist_ok=True)


# ============================================================
# 2. STREAMLIT CONFIGURATION
# ============================================================

st.set_page_config(
    page_title="Company One-Pager Generator",
    page_icon="📄",
    layout="wide"
)


# ============================================================
# 3. SESSION STATE
# ============================================================

DEFAULT_STATE = {
    "final_data": None,
    "provenance": None,
    "generated_pptx": None,
    "generation_logs": "",
    "stage": "input",
    "preview_version": 0
}

for key, value in DEFAULT_STATE.items():
    if key not in st.session_state:
        st.session_state[key] = value


# ============================================================
# 4. HELPER FUNCTIONS
# ============================================================

def save_json(data, file_path):
    """Save data as formatted JSON."""

    file_path.parent.mkdir(parents=True, exist_ok=True)

    with open(file_path, "w", encoding="utf-8") as file:
        json.dump(
            data,
            file,
            indent=4,
            ensure_ascii=False,
            default=str
        )


def load_json(file_path):
    """Read JSON from disk."""

    with open(file_path, "r", encoding="utf-8") as file:
        return json.load(file)


def get_plain_dict(data):
    """Convert a Pydantic model into a dictionary."""

    if hasattr(data, "model_dump"):
        return data.model_dump(mode="json")

    if isinstance(data, dict):
        return data

    raise TypeError(
        "Expected a dictionary or Pydantic model."
    )


class Tee:
    """Send print output to both terminal and a memory buffer."""

    def __init__(self, *streams):
        self.streams = streams

    def write(self, message):
        for stream in self.streams:
            stream.write(message)
            stream.flush()

    def flush(self):
        for stream in self.streams:
            stream.flush()


def validate_inputs(company_name, product_name, uploaded_file):

    if not company_name.strip():
        st.error("Please enter the company name.")
        return False

    if not product_name.strip():
        st.error("Please enter the product name.")
        return False

    if uploaded_file is None:
        st.error("Please upload a questionnaire.")
        return False

    return True


def clear_previous_output():
    """Prevent an older PPTX from being mistaken for the new one."""

    if PPTX_OUTPUT_FILE.exists():
        PPTX_OUTPUT_FILE.unlink()


# ============================================================
# 5. SAVE FINAL JSON FILES
# ============================================================

def save_final_json(final_data):

    # This is the source used by the existing PPTX generator.
    save_json(final_data, PPTX_INPUT_JSON)

    # Compatibility copy for the logo extraction pipeline.
    save_json(final_data, LOGO_INPUT_JSON)


# ============================================================
# 6. INITIAL EXTRACTION PIPELINE
# ============================================================

def run_one_pager_pipeline(
    company_name,
    product_name,
    uploaded_file,
    progress,
    status
):
    """
    Run the original extraction pipeline.

    This function is called only during initial generation.
    Editing and regeneration do not rerun the LLM.
    """

    # --------------------------------------------------------
    # STEP 1: QUESTIONNAIRE READING
    # --------------------------------------------------------

    status.update(
        label="Step 1/12: Reading questionnaire...",
        state="running"
    )

    progress.progress(5)

    questionnaire_result = read_questionnaire(uploaded_file)

    questionnaire_text = questionnaire_result.get(
        "extracted_text",
        ""
    )

    if not questionnaire_text.strip():
        raise ValueError(
            "No readable text was extracted from the questionnaire."
        )

    # --------------------------------------------------------
    # STEP 2: QUESTIONNAIRE EXTRACTION
    # --------------------------------------------------------

    status.update(
        label="Step 2/12: Extracting questionnaire information...",
        state="running"
    )

    progress.progress(13)

    (
        questionnaire_data,
        questionnaire_evidence,
        verification
    ) = extract_from_questionnaire(
        questionnaire_text=questionnaire_text,
        company_name=company_name.strip(),
        product_name=product_name.strip(),
        return_verification=True
    )

    # --------------------------------------------------------
    # STEP 3: MISSING-FIELD DETECTION
    # --------------------------------------------------------

    status.update(
        label="Step 3/12: Identifying missing fields...",
        state="running"
    )

    progress.progress(21)

    missing_info = detect_missing_fields(
        questionnaire_data
    )

    all_missing_fields = missing_info.get(
        "all_missing_fields",
        []
    )

    # --------------------------------------------------------
    # STEP 4: DDGS SEARCH AND IDENTITY VERIFICATION
    # --------------------------------------------------------

    status.update(
        label="Step 4/12: Searching and verifying webpages...",
        state="running"
    )

    progress.progress(29)

    if all_missing_fields:

        raw_search_results = search_missing_fields(
            company_name=company_name.strip(),
            product_name=product_name.strip(),
            missing_report=missing_info
        )

        print("\nRaw DDGS search completed.")

        print("\n" + "=" * 60)
        print("COMPANY IDENTITY VERIFICATION")
        print("=" * 60)

        verified_results = filter_search_results_by_identity(
            search_output=raw_search_results,
            company_name=company_name.strip(),
            official_domain=None
        )

        total_verified = 0
        total_rejected = 0

        for field, field_data in verified_results.items():

            accepted = field_data.get("results", [])
            rejected = field_data.get("rejected_results", [])

            total_verified += len(accepted)
            total_rejected += len(rejected)

            print(f"\nField: {field}")
            print("Verified:", len(accepted))
            print("Rejected:", len(rejected))

        print("\nTotal verified:", total_verified)
        print("Total rejected:", total_rejected)

    else:

        print("\nNo missing fields. Skipping DDGS search.")

        verified_results = {}

    # --------------------------------------------------------
    # STEP 5: CRAWL VERIFIED WEBPAGES
    # --------------------------------------------------------

    status.update(
        label="Step 5/12: Crawling verified webpages...",
        state="running"
    )

    progress.progress(38)

    if verified_results:

        crawled_pages = crawl_search_results(
            verified_results
        )

    else:

        crawled_pages = []

    print("\nTotal crawled pages:", len(crawled_pages))

    # --------------------------------------------------------
    # STEP 6: TEXT CHUNKING
    # --------------------------------------------------------

    status.update(
        label="Step 6/12: Splitting webpage content...",
        state="running"
    )

    progress.progress(48)

    if crawled_pages:

        chunks = chunk_crawled_pages(
            crawled_pages
        )

    else:

        chunks = []

    print("\nTotal text chunks:", len(chunks))

    # --------------------------------------------------------
    # STEP 7: RELEVANCE FILTERING
    # --------------------------------------------------------

    status.update(
        label="Step 7/12: Filtering relevant evidence...",
        state="running"
    )

    progress.progress(58)

    if chunks:

        filtered_results = filter_chunks_for_missing_fields(
            chunks=chunks,
            missing_report=missing_info,
            top_k=3,
            minimum_score=1
        )

    else:

        filtered_results = {}

    total_relevant = sum(
        result.get("chunks_found", 0)
        for result in filtered_results.values()
    )

    print("\nTotal relevant chunks:", total_relevant)

    # --------------------------------------------------------
    # STEP 8: WEB EXTRACTION
    # --------------------------------------------------------

    status.update(
        label="Step 8/12: Extracting information from web evidence...",
        state="running"
    )

    progress.progress(68)

    if filtered_results:

        web_results = extract_from_web(
            filtered_results
        )

    else:

        web_results = {}

    # --------------------------------------------------------
    # STEP 9: MERGE RESULTS
    # --------------------------------------------------------

    status.update(
        label="Step 9/12: Combining extraction results...",
        state="running"
    )

    progress.progress(77)

    final_json, provenance = merge_extractions(
        questionnaire_data=questionnaire_data,
        web_results=web_results
    )

    final_json = get_plain_dict(final_json)

    final_json.setdefault("company", {})
    final_json.setdefault("product", {})

    # User-entered names always take priority.
    final_json["company"]["company_name"] = (
        company_name.strip()
    )

    final_json["product"]["product_name"] = (
        product_name.strip()
    )

    # --------------------------------------------------------
    # STEP 10: SAVE JSON AND PROVENANCE
    # --------------------------------------------------------

    status.update(
        label="Step 10/12: Saving extracted information...",
        state="running"
    )

    progress.progress(83)

    save_final_json(final_json)

    save_json(
        provenance,
        PROVENANCE_FILE
    )

    # --------------------------------------------------------
    # STEP 11 AND 12: LOGO AND PPTX GENERATION
    # --------------------------------------------------------

    status.update(
        label="Step 11/12: Extracting logos...",
        state="running"
    )

    progress.progress(90)

    regenerate_output(
        final_json,
        progress,
        status,
        initial=True
    )

    return {
        "final_json": final_json,
        "provenance": provenance,
        "questionnaire_evidence": questionnaire_evidence,
        "verification": verification,
        "missing_info": missing_info,
        "search_results": verified_results,
        "crawled_pages": crawled_pages,
        "chunks": chunks,
        "filtered_results": filtered_results,
        "web_results": web_results
    }


# ============================================================
# 7. LOGO EXTRACTION AND PPTX REGENERATION
# ============================================================

def regenerate_output(
    final_data,
    progress=None,
    status=None,
    initial=False
):
    """
    Use ONLY the current final JSON for logo extraction.

    refresh=True forces the extractor to bypass its download
    cache and try fetching the current entries again.
    """

    print("\n" + "=" * 65)
    print("FINAL DATA: LOGO EXTRACTION")
    print("=" * 65)

    # Save the exact current answers before extracting logos.
    save_final_json(final_data)

    # Remove the previous PPTX to prevent stale downloads.
    clear_previous_output()

    log_buffer = io.StringIO()
    terminal = Tee(
        __import__("sys").stdout,
        log_buffer
    )

    with redirect_stdout(terminal):

        logo_extractor.run_batch(
            schema_path=PPTX_INPUT_JSON,
            out_path=LOGO_OUTPUT_JSON,
            logo_dir=LOGO_DIR,
            domains_file=BASE_DIR / "company_domains.json",
            max_per_row=4,
            refresh=True
        )

    if status is not None:

        status.update(
            label="Step 12/12: Generating editable PowerPoint...",
            state="running"
        )

    if progress is not None:
        progress.progress(96)

    print("\nGenerating PowerPoint from final edited data...")

    # Existing generator reads its configured JSON and logo folders.
    generate_presentation()

    if not PPTX_OUTPUT_FILE.exists():

        raise FileNotFoundError(
            "PPTX generation completed, but the expected file "
            f"was not found: {PPTX_OUTPUT_FILE}"
        )

    if PPTX_OUTPUT_FILE.stat().st_size == 0:

        raise ValueError(
            "The generated PowerPoint file is empty."
        )

    if progress is not None:
        progress.progress(100)

    if status is not None:

        status.update(
            label="One-Pager generated successfully!",
            state="complete"
        )

    return log_buffer.getvalue()


# ============================================================
# 8. EDITABLE FIELD INTERFACE
# ============================================================

def edit_section(section_name, section_data, section_key):
    """
    Display every field and its answer as an editable input.

    List fields can be edited one entry per line.
    """

    if not isinstance(section_data, dict):
        return section_data

    edited_data = {}

    st.subheader(section_name)

    for field_name, original_value in section_data.items():

        field_label = field_name.replace(
            "_", " "
        ).title()

        widget_key = f"{section_key}_{field_name}"

        # ----------------------------------------------------
        # LIST FIELDS
        # ----------------------------------------------------

        if isinstance(original_value, list):

            display_value = "\n".join(
                str(item) for item in original_value
            )

            edited_value = st.text_area(
                field_label,
                value=display_value,
                key=widget_key,
                help="Enter one item per line. Remove a line to remove an item."
            )

            edited_data[field_name] = [
                line.strip()
                for line in edited_value.splitlines()
                if line.strip()
            ]

        # ----------------------------------------------------
        # DICTIONARY FIELDS
        # ----------------------------------------------------

        elif isinstance(original_value, dict):

            display_value = json.dumps(
                original_value,
                indent=2,
                ensure_ascii=False
            )

            edited_value = st.text_area(
                field_label,
                value=display_value,
                key=widget_key
            )

            try:
                edited_data[field_name] = json.loads(
                    edited_value
                )

            except json.JSONDecodeError:

                st.warning(
                    f"{field_label}: Please enter valid JSON."
                )

                edited_data[field_name] = original_value

        # ----------------------------------------------------
        # NORMAL TEXT FIELDS
        # ----------------------------------------------------

        else:

            display_value = (
                ""
                if original_value is None
                else str(original_value)
            )

            edited_value = st.text_area(
                field_label,
                value=display_value,
                key=widget_key,
                height=90
            )

            edited_data[field_name] = (
                edited_value.strip()
                if edited_value.strip()
                else None
            )

    return edited_data


def get_edited_final_data(original_data):
    """Create a new copy containing the user's edited answers."""

    edited_data = deepcopy(original_data)

    st.header("Review and Edit Extracted Information")

    st.info(
        "Edit any answer below. For customers, GTM partners and "
        "competitors, enter one organisation per line. "
        "Removing an entry also removes it from the next generated PPTX."
    )

    company_data = edited_data.get("company", {})
    product_data = edited_data.get("product", {})

    company_data = edit_section(
        "Company Information",
        company_data,
        "company"
    )

    product_data = edit_section(
        "Product Information",
        product_data,
        "product"
    )

    edited_data["company"] = company_data
    edited_data["product"] = product_data

    return edited_data


# ============================================================
# 9. POWERPOINT PREVIEW
# ============================================================

def convert_pptx_to_pdf(pptx_path):
    """
    Convert the generated PowerPoint to PDF using LibreOffice.

    Requires LibreOffice to be installed and soffice available
    in the system PATH.
    """

    pptx_path = Path(pptx_path)

    with tempfile.TemporaryDirectory() as temp_dir:

        temp_path = Path(temp_dir)

        command = [
            "soffice",
            "--headless",
            "--convert-to",
            "pdf",
            "--outdir",
            str(temp_path),
            str(pptx_path)
        ]

        result = subprocess.run(
            command,
            capture_output=True,
            text=True,
            timeout=120
        )

        pdf_path = temp_path / (
            pptx_path.stem + ".pdf"
        )

        if result.returncode != 0 or not pdf_path.exists():

            raise RuntimeError(
                "PowerPoint preview conversion failed.\n"
                + result.stderr
                + "\n"
                + result.stdout
            )

        return pdf_path.read_bytes()


def display_pdf_preview(pdf_bytes):
    """Embed the actual converted PowerPoint as a PDF preview."""

    encoded_pdf = base64.b64encode(
        pdf_bytes
    ).decode("utf-8")

    pdf_html = f"""
        <iframe
            src="data:application/pdf;base64,{encoded_pdf}"
            width="100%"
            height="750"
            style="border: none;">
        </iframe>
    """

    st.components.v1.html(
        pdf_html,
        height=770,
        scrolling=True
    )


# ============================================================
# 10. FRONTEND - USER INPUT
# ============================================================

st.title("Company One-Pager Generator")

st.write(
    "Generate an editable company and product one-pager "
    "using questionnaire information and verified web sources."
)

st.divider()

st.subheader("Company and Product Information")

company_name = st.text_input(
    "Company Name",
    placeholder="Enter company name"
)

product_name = st.text_input(
    "Product Name",
    placeholder="Enter product name"
)

uploaded_file = st.file_uploader(
    "Upload Questionnaire",
    type=["pdf", "docx", "doc", "pptx", "txt"]
)


# ============================================================
# 11. INITIAL GENERATION BUTTON
# ============================================================

if st.button(
    "Generate One-Pager",
    type="primary",
    use_container_width=True
):

    if validate_inputs(
        company_name,
        product_name,
        uploaded_file
    ):

        # Reset previous generation state.
        st.session_state.final_data = None
        st.session_state.provenance = None
        st.session_state.generated_pptx = None
        st.session_state.generation_logs = ""
        st.session_state.stage = "input"

        progress = st.progress(0)

        try:

            with st.status(
                "Starting One-Pager generation...",
                expanded=True
            ) as status:

                result = run_one_pager_pipeline(
                    company_name=company_name,
                    product_name=product_name,
                    uploaded_file=uploaded_file,
                    progress=progress,
                    status=status
                )

                st.session_state.final_data = (
                    result["final_json"]
                )

                st.session_state.provenance = (
                    result["provenance"]
                )

                st.session_state.generated_pptx = str(
                    PPTX_OUTPUT_FILE
                )

                st.session_state.stage = "review"

                st.session_state.generation_logs = (
                    "Initial generation completed."
                )

            st.success(
                "Initial One-Pager generated successfully!"
            )

        except Exception as error:

            st.error("One-Pager generation failed.")
            st.exception(error)


# ============================================================
# 12. FRONTEND - REVIEW AND EDIT
# ============================================================

if st.session_state.final_data is not None:

    st.divider()

    edited_final_data = get_edited_final_data(
        st.session_state.final_data
    )

    # --------------------------------------------------------
    # REGENERATE BUTTON
    # --------------------------------------------------------

    st.divider()

    st.subheader("Regenerate One-Pager")

    if st.button(
        "Save Changes and Regenerate PPTX",
        type="primary",
        use_container_width=True
    ):

        progress = st.progress(0)

        try:

            with st.status(
                "Applying your edits...",
                expanded=True
            ) as status:

                # User-edited values become the new source of truth.
                st.session_state.final_data = deepcopy(
                    edited_final_data
                )

                # Save final data before logo extraction.
                save_final_json(
                    st.session_state.final_data
                )

                # Refresh logos and regenerate PPTX.
                logs = regenerate_output(
                    final_data=st.session_state.final_data,
                    progress=progress,
                    status=status
                )

                st.session_state.generation_logs = logs

                st.session_state.generated_pptx = str(
                    PPTX_OUTPUT_FILE
                )

                st.session_state.preview_version += 1

            st.success(
                "Updated One-Pager generated successfully!"
            )

        except Exception as error:

            st.error("Regeneration failed.")
            st.exception(error)

    # --------------------------------------------------------
    # DISPLAY LOGO EXTRACTION LOGS
    # --------------------------------------------------------

    if st.session_state.generation_logs:

        with st.expander(
            "View Logo Extraction Logs",
            expanded=False
        ):

            st.text(
                st.session_state.generation_logs
            )

    # --------------------------------------------------------
    # FINAL JSON PREVIEW
    # --------------------------------------------------------

    with st.expander(
        "View Final JSON",
        expanded=False
    ):

        st.json(
            edited_final_data
        )

    # --------------------------------------------------------
    # POWERPOINT PREVIEW
    # --------------------------------------------------------

    st.divider()

    st.header("PowerPoint Preview")

    pptx_path = st.session_state.generated_pptx

    if (
        pptx_path
        and Path(pptx_path).exists()
        and Path(pptx_path).stat().st_size > 0
    ):

        try:

            pdf_bytes = convert_pptx_to_pdf(
                pptx_path
            )

            display_pdf_preview(pdf_bytes)

        except Exception as error:

            st.warning(
                "The PowerPoint was generated, but the "
                "in-app preview could not be displayed."
            )

            st.code(str(error))

            st.info(
                "Install LibreOffice and ensure 'soffice' "
                "is available in your system PATH."
            )

    else:

        st.info(
            "Generate the PowerPoint to see its preview here."
        )

    # --------------------------------------------------------
    # DOWNLOAD FINAL POWERPOINT
    # --------------------------------------------------------

    st.divider()

    st.header("Download Your One-Pager")

    if (
        pptx_path
        and Path(pptx_path).exists()
    ):

        with open(pptx_path, "rb") as file:

            pptx_bytes = file.read()

        st.download_button(
            label="Download Editable PowerPoint",
            data=pptx_bytes,
            file_name="company_one_pager.pptx",
            mime=(
                "application/vnd.openxmlformats-officedocument."
                "presentationml.presentation"
            ),
            type="primary",
            use_container_width=True
        )

    else:

        st.info(
            "The PowerPoint file is not available yet."
        )
