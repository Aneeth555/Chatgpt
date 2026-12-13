
import base64
import copy
import json
import pythoncom
import win32com.client
import streamlit as st
import streamlit.components.v1 as components

from pathlib import Path

# ============================================================
# 1. PROJECT PATHS
# ============================================================

BASE_DIR = Path(__file__).resolve().parent

OUTPUT_DIR = BASE_DIR / "output"

# Logo extractor input JSON
LOGO_INPUT_JSON = OUTPUT_DIR / "final_one_pager.json"

# PPTX generator input JSON
PPTX_INPUT_JSON = OUTPUT_DIR / "final one pager.json"

# Provenance output
PROVENANCE_FILE = OUTPUT_DIR / "extraction_sources.json"

# Generated PowerPoint and PDF
PPTX_OUTPUT_FILE = OUTPUT_DIR / "final_one_pager.pptx"
PDF_OUTPUT_FILE = OUTPUT_DIR / "final_one_pager_preview.pdf"

OUTPUT_DIR.mkdir(parents=True, exist_ok=True)


# ============================================================
# 2. IMPORT EXISTING BACKEND MODULES
# ============================================================

# Step 1: Questionnaire reader
from document_processing.questionnaire_reader import (
    read_questionnaire
)

# Step 2: Questionnaire extraction
from llm.questionnaire_extractor import (
    extract_from_questionnaire
)

# Step 3: Missing field detection
from processing.missing_field_detector import (
    detect_missing_fields
)

# Step 4: DDGS search
from search.ddgs_search import (
    search_missing_fields
)

# Step 5: Company identity verification
from processing.company_identity import (
    filter_search_results_by_identity
)

# Step 6: Crawl4AI
from crawlings.crawl4ai_extractor import (
    crawl_search_results
)

# Step 7: Text chunking
from crawlings.text_chunker import (
    chunk_crawled_pages
)

# Step 8: Relevance filtering
from processing.relevance_filter import (
    filter_chunks_for_missing_fields
)

# Step 9: Web extraction
from llm.web_extractor import (
    extract_from_web
)

# Step 10: Merge results
from processing.merge_results import (
    merge_extractions
)

# Step 11: Logo extraction
from pptx_generation import logo_extractor

# Step 12: PowerPoint generation
from pptx_generation.pptx_generator import (
    generate_presentation
)


# ============================================================
# 3. STREAMLIT CONFIGURATION
# ============================================================

st.set_page_config(
    page_title="Company One-Pager Generator",
    page_icon="📄",
    layout="wide"
)


# ============================================================
# 4. SESSION STATE
# ============================================================

DEFAULT_SESSION_VALUES = {
    "generated_pptx": None,
    "generated_pdf": None,
    "final_data": None,
    "provenance": None,
    "show_editor": False,
    "generation_logs": "",
    "company_name": "",
    "product_name": ""
}

for key, value in DEFAULT_SESSION_VALUES.items():

    if key not in st.session_state:
        st.session_state[key] = value


# ============================================================
# 5. HELPER FUNCTIONS
# ============================================================

def save_json(data, file_path):
    """
    Save Python data as formatted JSON.
    """

    file_path.parent.mkdir(
        parents=True,
        exist_ok=True
    )

    with open(
        file_path,
        "w",
        encoding="utf-8"
    ) as file:

        json.dump(
            data,
            file,
            indent=4,
            ensure_ascii=False,
            default=str
        )


def get_plain_dict(data):
    """
    Convert a Pydantic model into a Python dictionary.
    """

    if hasattr(data, "model_dump"):
        return data.model_dump(mode="json")

    if isinstance(data, dict):
        return copy.deepcopy(data)

    raise TypeError(
        "Expected a dictionary or Pydantic model."
    )


def validate_inputs(
    company_name,
    product_name,
    uploaded_file
):
    """
    Validate frontend inputs.
    """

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


# ============================================================
# 6. POWERPOINT TO PDF CONVERSION
# ============================================================

def convert_pptx_to_pdf(pptx_path, pdf_path):
    """
    Convert the generated PowerPoint into PDF
    using Microsoft PowerPoint automation.

    Requires:
        Microsoft PowerPoint
        pywin32
    """

    pptx_path = Path(pptx_path)
    pdf_path = Path(pdf_path)

    if not pptx_path.exists():

        raise FileNotFoundError(
            f"PowerPoint file not found: {pptx_path}"
        )

    pdf_path.parent.mkdir(
        parents=True,
        exist_ok=True
    )

    if pdf_path.exists():
        pdf_path.unlink()

    powerpoint = None
    presentation = None

    pythoncom.CoInitialize()

    try:

        print("\nConverting PowerPoint to PDF...")

        powerpoint = win32com.client.DispatchEx(
            "PowerPoint.Application"
        )

        powerpoint.Visible = 1

        presentation = powerpoint.Presentations.Open(
            str(pptx_path.resolve()),
            ReadOnly=True,
            Untitled=False,
            WithWindow=False
        )

        # 2 = PDF format
        presentation.ExportAsFixedFormat(
            str(pdf_path.resolve()),
            2
        )

        presentation.Close()
        presentation = None

        if not pdf_path.exists():

            raise RuntimeError(
                "PowerPoint did not create the PDF file."
            )

        print("PDF preview created successfully:")
        print(pdf_path)

    finally:

        if presentation is not None:

            try:
                presentation.Close()
            except Exception:
                pass

        if powerpoint is not None:

            try:
                powerpoint.Quit()
            except Exception:
                pass

        pythoncom.CoUninitialize()


# ============================================================
# 7. DISPLAY PDF PREVIEW
# ============================================================

def display_pdf_preview(pdf_path):
    """
    Display the PDF inside Streamlit.
    """

    pdf_path = Path(pdf_path)

    if not pdf_path.exists():

        st.error("PDF preview is unavailable.")
        return

    with open(pdf_path, "rb") as file:

        pdf_bytes = file.read()

    base64_pdf = base64.b64encode(
        pdf_bytes
    ).decode("utf-8")

    pdf_display = f"""
    <iframe
        src="data:application/pdf;base64,{base64_pdf}"
        width="100%"
        height="750"
        type="application/pdf"
        style="border: 1px solid #cccccc; border-radius: 8px;">
    </iframe>
    """

    components.html(
        pdf_display,
        height=770,
        scrolling=True
    )


# ============================================================
# 8. GENERATE LOGOS, PPTX AND PDF
# ============================================================

def generate_output_files(final_json):
    """
    Generate logos, editable PowerPoint and PDF preview.

    This function is used both:
    1. After initial extraction.
    2. After the user edits the extracted information.
    """

    print("\n" + "=" * 65)
    print("GENERATING ONE-PAGER OUTPUT")
    print("=" * 65)

    OUTPUT_DIR.mkdir(
        parents=True,
        exist_ok=True
    )

    # Save both JSON filenames expected by the
    # existing logo extractor and PPTX generator.

    save_json(
        final_json,
        LOGO_INPUT_JSON
    )

    save_json(
        final_json,
        PPTX_INPUT_JSON
    )

    # Remove old outputs to prevent stale downloads.

    if PPTX_OUTPUT_FILE.exists():
        PPTX_OUTPUT_FILE.unlink()

    if PDF_OUTPUT_FILE.exists():
        PDF_OUTPUT_FILE.unlink()

    # --------------------------------------------------------
    # STEP 1: LOGO EXTRACTION
    # --------------------------------------------------------

    print("\nSTEP 1: LOGO EXTRACTION")

    # Your existing logo_extractor.py exposes main().
    # It does not expose run_batch().

    logo_extractor.main()

    print("\nLogo extraction completed.")

    # --------------------------------------------------------
    # STEP 2: POWERPOINT GENERATION
    # --------------------------------------------------------

    print("\nSTEP 2: POWERPOINT GENERATION")

    generate_presentation()

    if not PPTX_OUTPUT_FILE.exists():

        raise FileNotFoundError(
            "PowerPoint generation completed, but the "
            f"expected file was not found: {PPTX_OUTPUT_FILE}"
        )

    print("\nPowerPoint generated successfully.")

    # --------------------------------------------------------
    # STEP 3: PDF CONVERSION
    # --------------------------------------------------------

    print("\nSTEP 3: PDF CONVERSION")

    convert_pptx_to_pdf(
        PPTX_OUTPUT_FILE,
        PDF_OUTPUT_FILE
    )

    print("\nAll output files generated successfully.")

    return {
        "pptx": PPTX_OUTPUT_FILE,
        "pdf": PDF_OUTPUT_FILE
    }


# ============================================================
# 9. MAIN BACKEND PIPELINE
# ============================================================

def run_one_pager_pipeline(
    company_name,
    product_name,
    uploaded_file,
    progress,
    status
):
    """
    Execute the complete Company One-Pager pipeline.

    Pipeline:

    1. Questionnaire reader
    2. Questionnaire extractor
    3. Missing-field detector
    4. DDGS search
    5. Company identity verification
    6. Crawl4AI
    7. Text chunking
    8. Relevance filtering
    9. Web extraction
    10. Merge results
    11. Save JSON and provenance
    12. Logo extraction
    13. PPTX generation
    14. PDF conversion
    """

    # --------------------------------------------------------
    # STEP 1: QUESTIONNAIRE READER
    # --------------------------------------------------------

    status.update(
        label="Step 1/10: Reading questionnaire...",
        state="running"
    )

    progress.progress(5)

    print("\nSTEP 1: READING QUESTIONNAIRE")

    questionnaire_result = read_questionnaire(
        uploaded_file
    )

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
        label="Step 2/10: Extracting questionnaire information...",
        state="running"
    )

    progress.progress(15)

    print("\nSTEP 2: QUESTIONNAIRE EXTRACTION")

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
    # STEP 3: MISSING FIELD DETECTION
    # --------------------------------------------------------

    status.update(
        label="Step 3/10: Identifying missing fields...",
        state="running"
    )

    progress.progress(23)

    print("\nSTEP 3: MISSING FIELD DETECTION")

    missing_info = detect_missing_fields(
        questionnaire_data
    )

    all_missing_fields = missing_info.get(
        "all_missing_fields",
        []
    )

    print("Missing fields:", all_missing_fields)

    # Default values for cases where no web search is needed.

    search_results = {}
    verified_results = {}
    crawled_pages = []
    chunks = []
    filtered_results = {}
    web_results = {}

    # --------------------------------------------------------
    # STEP 4: DDGS SEARCH
    # --------------------------------------------------------

    status.update(
        label="Step 4/10: Searching for missing information...",
        state="running"
    )

    progress.progress(32)

    print("\nSTEP 4: DDGS SEARCH")

    if all_missing_fields:

        search_results = search_missing_fields(
            company_name=company_name.strip(),
            product_name=product_name.strip(),
            missing_report=missing_info
        )

        print("\nRaw DDGS search completed.")

        # ----------------------------------------------------
        # STEP 5: COMPANY IDENTITY VERIFICATION
        # ----------------------------------------------------

        status.update(
            label="Step 5/10: Verifying company identity...",
            state="running"
        )

        progress.progress(40)

        print("\nCOMPANY IDENTITY VERIFICATION")

        verified_results = filter_search_results_by_identity(
            search_output=search_results,
            company_name=company_name.strip(),
            official_domain=None
        )

        total_verified = 0
        total_rejected = 0

        for field, field_data in verified_results.items():

            accepted = field_data.get(
                "results",
                []
            )

            rejected = field_data.get(
                "rejected_results",
                []
            )

            total_verified += len(accepted)
            total_rejected += len(rejected)

            print(f"\nField: {field}")

            print(
                "Verified results:",
                len(accepted)
            )

            print(
                "Rejected results:",
                len(rejected)
            )

            for result in accepted:

                print(
                    "[VERIFIED]",
                    result.get("title", ""),
                    result.get("url", "")
                )

            for result in rejected:

                print(
                    "[REJECTED]",
                    result.get("title", ""),
                    result.get("url", "")
                )

        print("\nIdentity verification summary")
        print("Total verified:", total_verified)
        print("Total rejected:", total_rejected)

    else:

        print("\nNo missing fields. Skipping web search.")

        progress.progress(40)

    # --------------------------------------------------------
    # STEP 6: CRAWL4AI
    # --------------------------------------------------------

    status.update(
        label="Step 6/10: Crawling verified webpages...",
        state="running"
    )

    progress.progress(50)

    print("\nSTEP 6: CRAWL4AI")

    if verified_results:

        # Pass the complete field-grouped search dictionary.
        # The crawler collects unique verified URLs.

        crawled_pages = crawl_search_results(
            verified_results
        )

    print(
        "Total crawled pages:",
        len(crawled_pages)
    )

    # --------------------------------------------------------
    # STEP 7: TEXT CHUNKING
    # --------------------------------------------------------

    status.update(
        label="Step 7/10: Splitting webpage content into chunks...",
        state="running"
    )

    progress.progress(59)

    print("\nSTEP 7: TEXT CHUNKING")

    if crawled_pages:

        chunks = chunk_crawled_pages(
            crawled_pages
        )

    print(
        "Total text chunks:",
        len(chunks)
    )

    # --------------------------------------------------------
    # STEP 8: RELEVANCE FILTERING
    # --------------------------------------------------------

    status.update(
        label="Step 8/10: Filtering relevant evidence...",
        state="running"
    )

    progress.progress(68)

    print("\nSTEP 8: RELEVANCE FILTERING")

    if chunks:

        filtered_results = filter_chunks_for_missing_fields(
            chunks=chunks,
            missing_report=missing_info,
            top_k=3,
            minimum_score=1
        )

    total_relevant_chunks = 0

    for field, result in filtered_results.items():

        count = result.get(
            "chunks_found",
            0
        )

        total_relevant_chunks += count

        print(f"\nField: {field}")
        print("Relevant chunks:", count)

        for evidence in result.get("evidence", []):

            print(
                "Score:",
                evidence.get("relevance_score")
            )

            print(
                "Source:",
                evidence.get("url")
            )

            print(
                "Preview:",
                evidence.get("text", "")[:200].replace(
                    "\n",
                    " "
                )
            )

    print(
        "\nTotal relevant chunks:",
        total_relevant_chunks
    )

    # --------------------------------------------------------
    # STEP 9: WEB EXTRACTION
    # --------------------------------------------------------

    status.update(
        label="Step 9/10: Extracting information from web evidence...",
        state="running"
    )

    progress.progress(77)

    print("\nSTEP 9: WEB EXTRACTION")

    if filtered_results:

        web_results = extract_from_web(
            filtered_results
        )

    # --------------------------------------------------------
    # STEP 10: MERGE RESULTS
    # --------------------------------------------------------

    status.update(
        label="Step 10/10: Merging and preparing final information...",
        state="running"
    )

    progress.progress(85)

    print("\nSTEP 10: MERGING RESULTS")

    final_json, provenance = merge_extractions(
        questionnaire_data=questionnaire_data,
        web_results=web_results
    )

    final_json = get_plain_dict(
        final_json
    )

    # Keep the names entered by the user authoritative.

    final_json.setdefault("company", {})
    final_json.setdefault("product", {})

    final_json["company"]["company_name"] = (
        company_name.strip()
    )

    final_json["product"]["product_name"] = (
        product_name.strip()
    )

    print("\nFINAL ONE-PAGER JSON")

    print(
        json.dumps(
            final_json,
            indent=4,
            ensure_ascii=False,
            default=str
        )
    )

    # Save provenance.

    save_json(
        provenance,
        PROVENANCE_FILE
    )

    # --------------------------------------------------------
    # GENERATE LOGOS, PPTX AND PDF
    # --------------------------------------------------------

    status.update(
        label="Generating logos, PowerPoint and PDF preview...",
        state="running"
    )

    progress.progress(90)

    generated_files = generate_output_files(
        final_json
    )

    progress.progress(100)

    status.update(
        label="One-Pager generated successfully!",
        state="complete"
    )

    return {
        "final_json": final_json,
        "provenance": provenance,
        "questionnaire_evidence": questionnaire_evidence,
        "verification": verification,
        "missing_info": missing_info,
        "search_results": search_results,
        "verified_results": verified_results,
        "crawled_pages": crawled_pages,
        "chunks": chunks,
        "filtered_results": filtered_results,
        "web_results": web_results,
        "pptx_path": generated_files["pptx"],
        "pdf_path": generated_files["pdf"]
    }


# ============================================================
# 10. EDITOR HELPER FUNCTIONS
# ============================================================

def value_to_editor_text(value):
    """
    Convert existing JSON values into editable text.
    """

    if value is None:
        return ""

    if isinstance(value, (dict, list)):

        return json.dumps(
            value,
            ensure_ascii=False,
            indent=2
        )

    return str(value)


def parse_editor_value(edited_text, original_value):
    """
    Convert edited text back into the original data type.
    """

    if not edited_text.strip():

        return None

    if isinstance(original_value, list):

        try:
            parsed = json.loads(edited_text)

            if isinstance(parsed, list):
                return parsed

        except json.JSONDecodeError:
            pass

        return [
            item.strip()
            for item in edited_text.splitlines()
            if item.strip()
        ]

    if isinstance(original_value, dict):

        parsed = json.loads(edited_text)

        if not isinstance(parsed, dict):

            raise ValueError(
                "This field must contain a JSON object."
            )

        return parsed

    if isinstance(original_value, bool):

        return edited_text.strip().lower() in (
            "true",
            "yes",
            "1"
        )

    if isinstance(original_value, int):

        try:
            return int(edited_text)
        except ValueError:
            return edited_text

    if isinstance(original_value, float):

        try:
            return float(edited_text)
        except ValueError:
            return edited_text

    return edited_text.strip()


def update_final_data(original_data, edited_values):
    """
    Apply user edits to company and product JSON sections.
    """

    updated_data = copy.deepcopy(
        original_data
    )

    for section in ("company", "product"):

        original_section = original_data.get(
            section,
            {}
        )

        updated_data.setdefault(
            section,
            {}
        )

        for field, original_value in original_section.items():

            key = f"edit_{section}_{field}"

            if key not in edited_values:
                continue

            updated_value = parse_editor_value(
                edited_values[key],
                original_value
            )

            updated_data[section][field] = (
                updated_value
            )

    return updated_data


# ============================================================
# 11. STREAMLIT FRONTEND
# ============================================================

st.title("Company One-Pager Generator")

st.write(
    "Generate an editable company and product one-pager "
    "using questionnaire information and verified web sources."
)

st.divider()


# ============================================================
# INPUT SECTION
# ============================================================

st.subheader("Company and Product Information")

company_name = st.text_input(
    "Company Name",
    placeholder="Enter company name",
    key="input_company_name"
)

product_name = st.text_input(
    "Product Name",
    placeholder="Enter product name",
    key="input_product_name"
)

uploaded_file = st.file_uploader(
    "Upload Questionnaire",
    type=[
        "pdf",
        "docx",
        "doc",
        "pptx",
        "txt"
    ],
    help="Upload the company or product questionnaire."
)

st.divider()


# ============================================================
# GENERATE BUTTON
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

        st.session_state.generated_pptx = None
        st.session_state.generated_pdf = None
        st.session_state.final_data = None
        st.session_state.provenance = None
        st.session_state.show_editor = False

        st.session_state.company_name = company_name.strip()
        st.session_state.product_name = product_name.strip()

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

            st.session_state.generated_pptx = str(
                result["pptx_path"]
            )

            st.session_state.generated_pdf = str(
                result["pdf_path"]
            )

            st.session_state.final_data = (
                result["final_json"]
            )

            st.session_state.provenance = (
                result["provenance"]
            )

            st.success(
                "Your Company One-Pager has been generated!"
            )

        except Exception as error:

            st.error(
                "One-Pager generation failed."
            )

            st.exception(error)


# ============================================================
# 12. GENERATED ONE-PAGER PREVIEW
# ============================================================

if st.session_state.final_data is not None:

    st.divider()

    st.subheader("Generated One-Pager Preview")

    pdf_path = st.session_state.generated_pdf

    if pdf_path and Path(pdf_path).exists():

        display_pdf_preview(pdf_path)

    else:

        st.warning(
            "The PDF preview could not be found."
        )

    # --------------------------------------------------------
    # EDIT BUTTON
    # --------------------------------------------------------

    st.divider()

    if st.button(
        "✏️ Edit One-Pager",
        type="secondary",
        use_container_width=True
    ):

        st.session_state.show_editor = (
            not st.session_state.show_editor
        )


# ============================================================
# 13. EDIT FIELDS
# ============================================================

if (
    st.session_state.final_data is not None
    and st.session_state.show_editor
):

    st.divider()

    st.subheader("Edit One-Pager Information")

    st.info(
        "Modify the answers below. "
        "The generated PowerPoint will be updated "
        "when you save your changes."
    )

    edited_values = {}

    with st.form("one_pager_edit_form"):

        for section in ("company", "product"):

            section_data = st.session_state.final_data.get(
                section,
                {}
            )

            if not section_data:
                continue

            st.markdown(
                f"### {section.replace('_', ' ').title()} Information"
            )

            for field, original_value in section_data.items():

                field_label = field.replace(
                    "_",
                    " "
                ).title()

                editor_key = f"edit_{section}_{field}"

                editor_text = value_to_editor_text(
                    original_value
                )

                edited_values[editor_key] = st.text_area(
                    field_label,
                    value=editor_text,
                    key=editor_key,
                    height=100 if isinstance(
                        original_value,
                        (list, dict)
                    ) else 75
                )

        st.divider()

        save_changes = st.form_submit_button(
            "💾 Save Changes & Regenerate",
            type="primary",
            use_container_width=True
        )

    if save_changes:

        try:

            # Apply the edited values to a copy of the JSON.

            updated_final_data = update_final_data(
                st.session_state.final_data,
                edited_values
            )

            st.info(
                "Saving changes and regenerating the One-Pager..."
            )

            progress = st.progress(0)

            with st.status(
                "Regenerating your One-Pager...",
                expanded=True
            ) as status:

                status.update(
                    label="Saving edited information...",
                    state="running"
                )

                progress.progress(15)

                # Update the JSON and regenerate the outputs.

                generated_files = generate_output_files(
                    updated_final_data
                )

                progress.progress(100)

                status.update(
                    label="Updated One-Pager generated successfully!",
                    state="complete"
                )

            # Update Streamlit session state.

            st.session_state.final_data = (
                updated_final_data
            )

            st.session_state.generated_pptx = str(
                generated_files["pptx"]
            )

            st.session_state.generated_pdf = str(
                generated_files["pdf"]
            )

            st.session_state.show_editor = False

            st.success(
                "Your edited One-Pager has been regenerated successfully!"
            )

            st.rerun()

        except Exception as error:

            st.error(
                "Unable to save and regenerate the One-Pager."
            )

            st.exception(error)


# ============================================================
# 14. DOWNLOAD POWERPOINT
# ============================================================

if (
    st.session_state.final_data is not None
    and st.session_state.generated_pptx
):

    st.divider()

    st.subheader("Download Your One-Pager")

    pptx_path = Path(
        st.session_state.generated_pptx
    )

    if pptx_path.exists():

        with open(
            pptx_path,
            "rb"
        ) as file:

            pptx_bytes = file.read()

        st.download_button(
            label="⬇️ Download Editable PowerPoint",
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

        st.error(
            "The generated PowerPoint file could not be found."
        )


# ============================================================
# 15. FINAL JSON VIEW
# ============================================================

if st.session_state.final_data is not None:

    with st.expander(
        "View Final Extracted JSON",
        expanded=False
    ):

        st.json(
            st.session_state.final_data
        )
