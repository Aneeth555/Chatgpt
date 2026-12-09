
import streamlit as st
import json
import io
from pathlib import Path
from contextlib import redirect_stdout
from copy import deepcopy
from pptx.util import Pt

# ============================================================
# 1. PROJECT PATHS
# ============================================================

BASE_DIR = Path(__file__).resolve().parent

OUTPUT_DIR = BASE_DIR / "output"

# The logo extractor and PPTX generator currently expect
# different JSON filenames. The app writes both filenames.
LOGO_INPUT_JSON = OUTPUT_DIR / "final_one_pager.json"
PPTX_INPUT_JSON = OUTPUT_DIR / "final one pager.json"

PPTX_OUTPUT_FILE = OUTPUT_DIR / "final_one_pager.pptx"
PROVENANCE_FILE = OUTPUT_DIR / "extraction_sources.json"

OUTPUT_DIR.mkdir(parents=True, exist_ok=True)


# ============================================================
# 2. IMPORT EXISTING BACKEND MODULES
# ============================================================

# Step 1: Read uploaded questionnaire
from document_processing.questionnaire_reader import (
    read_questionnaire
)

# Step 2: Extract questionnaire information using Ollama
from llm.questionnaire_extractor import (
    extract_from_questionnaire
)

# Step 3: Identify missing fields
from processing.missing_field_detector import (
    detect_missing_fields
)

# Step 4: Search for missing information using DDGS
from search.ddgs_search import (
    search_missing_fields
)

# Step 5: Crawl identity-verified webpages
from crawlings.crawl4ai_extractor import (
    crawl_search_results
)

# Step 6: Split crawled webpage content into chunks
from crawlings.text_chunker import (
    chunk_crawled_pages
)

# Step 7: Filter chunks based on relevance and identity
from processing.relevance_filter import (
    filter_chunks_for_missing_fields
)

# Step 8: Extract missing information from web evidence
from llm.web_extractor import (
    extract_from_web
)

# Step 9: Merge questionnaire and web extraction results
from processing.merge_results import (
    merge_extractions
)

# Step 10: Extract original company, customer,
# partner and competitor logos
from pptx_generation import logo_extractor

# Step 11: Generate editable PowerPoint
from pptx_generation.pptx_generator import (
    generate_presentation
)


# ============================================================
# 3. STREAMLIT PAGE CONFIGURATION
# ============================================================

st.set_page_config(
    page_title="Company One-Pager Generator",
    page_icon="📄",
    layout="wide"
)


# ============================================================
# 4. SESSION STATE
# ============================================================

if "generated_pptx" not in st.session_state:
    st.session_state.generated_pptx = None

if "final_data" not in st.session_state:
    st.session_state.final_data = None

if "generation_logs" not in st.session_state:
    st.session_state.generation_logs = ""


# ============================================================
# 5. HELPER FUNCTIONS
# ============================================================

def save_json(data, file_path):
    """
    Save Python data as formatted JSON.
    """

    with open(file_path, "w", encoding="utf-8") as file:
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
        return data

    raise TypeError(
        "Expected a dictionary or Pydantic model."
    )


def validate_inputs(company_name, product_name, uploaded_file):
    """
    Validate the frontend inputs.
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
# 6. MAIN BACKEND PIPELINE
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
        5. Crawl4AI crawler
        6. Text chunking
        7. Relevance filtering
        8. Web extractor
        9. Merge questionnaire and web results
       10. Save final JSON and provenance
       11. Logo extraction
       12. PPTX generation
    """

    # --------------------------------------------------------
    # STEP 1: READ QUESTIONNAIRE
    # --------------------------------------------------------

    status.update(
        label="Step 1/12: Reading questionnaire...",
        state="running"
    )

    progress.progress(5)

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
    # STEP 4: DDGS SEARCH
    # --------------------------------------------------------

    status.update(
        label="Step 4/12: Searching for missing information...",
        state="running"
    )

    progress.progress(29)

    if all_missing_fields:

        search_results = search_missing_fields(
            company_name=company_name.strip(),
            product_name=product_name.strip(),
            missing_report=missing_info
        )

    else:
        search_results = {}

    # --------------------------------------------------------
    # STEP 5: CRAWL4AI
    # --------------------------------------------------------

    status.update(
        label="Step 5/12: Crawling verified webpages...",
        state="running"
    )

    progress.progress(38)

    if search_results:

        # Pass the complete field-grouped search dictionary.
        # The crawler itself collects unique verified URLs.
        crawled_pages = crawl_search_results(
            search_results
        )

    else:
        crawled_pages = []

    # --------------------------------------------------------
    # STEP 6: TEXT CHUNKING
    # --------------------------------------------------------

    status.update(
        label="Step 6/12: Splitting webpage content into chunks...",
        state="running"
    )

    progress.progress(48)

    chunks = chunk_crawled_pages(
        crawled_pages
    )

    # --------------------------------------------------------
    # STEP 7: RELEVANCE FILTERING
    # --------------------------------------------------------

    status.update(
        label="Step 7/12: Filtering relevant evidence...",
        state="running"
    )

    progress.progress(58)

    if chunks and all_missing_fields:

        filtered_evidence = filter_chunks_for_missing_fields(
            chunks=chunks,
            missing_report=missing_info,
            top_k=3
        )

    else:
        filtered_evidence = {}

    # --------------------------------------------------------
    # STEP 8: WEB EXTRACTION
    # --------------------------------------------------------

    status.update(
        label="Step 8/12: Extracting information from web evidence...",
        state="running"
    )

    progress.progress(68)

    if filtered_evidence:

        web_results = extract_from_web(
            filtered_evidence
        )

    else:
        web_results = {}

    # --------------------------------------------------------
    # STEP 9: MERGE EXTRACTION RESULTS
    # --------------------------------------------------------

    status.update(
        label="Step 9/12: Combining questionnaire and web results...",
        state="running"
    )

    progress.progress(77)

    final_json, provenance = merge_extractions(
        questionnaire_data=questionnaire_data,
        web_results=web_results
    )

    final_json = get_plain_dict(final_json)

    # Keep the user-provided names authoritative.
    final_json.setdefault("company", {})
    final_json.setdefault("product", {})

    final_json["company"]["company_name"] = (
        company_name.strip()
    )

    final_json["product"]["product_name"] = (
        product_name.strip()
    )

    # --------------------------------------------------------
    # STEP 10: SAVE FINAL JSON AND PROVENANCE
    # --------------------------------------------------------

    status.update(
        label="Step 10/12: Saving extracted information...",
        state="running"
    )

    progress.progress(83)

    # The logo extractor expects underscores.
    save_json(
        final_json,
        LOGO_INPUT_JSON
    )

    # The PPTX generator expects spaces.
    save_json(
        final_json,
        PPTX_INPUT_JSON
    )

    save_json(
        provenance,
        PROVENANCE_FILE
    )

    # --------------------------------------------------------
    # STEP 11: LOGO EXTRACTION
    # --------------------------------------------------------

    status.update(
        label="Step 11/12: Finding and downloading logos...",
        state="running"
    )

    progress.progress(90)

    logo_logs = io.StringIO()

    with redirect_stdout(logo_logs):
        logo_extractor.main()

    logo_log_text = logo_logs.getvalue()

    # --------------------------------------------------------
    # STEP 12: POWERPOINT GENERATION
    # --------------------------------------------------------

    status.update(
        label="Step 12/12: Generating editable PowerPoint...",
        state="running"
    )

    progress.progress(96)

    generate_presentation()

    if not PPTX_OUTPUT_FILE.exists():
        raise FileNotFoundError(
            "PowerPoint generation completed, but the expected "
            f"output file was not found: {PPTX_OUTPUT_FILE}"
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
        "crawled_pages": crawled_pages,
        "chunks": chunks,
        "filtered_evidence": filtered_evidence,
        "web_results": web_results,
        "logo_logs": logo_log_text,
        "pptx_path": PPTX_OUTPUT_FILE
    }


# ============================================================
# 7. FRONTEND
# ============================================================

st.title("Company One-Pager Generator")

st.write(
    "Generate an editable company and product one-pager "
    "from a questionnaire and verified web information."
)

st.divider()

# ------------------------------------------------------------
# INPUT SECTION
# ------------------------------------------------------------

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
    type=["pdf", "docx", "doc", "pptx", "txt"],
    help="Upload the company or product questionnaire."
)

st.divider()

# ------------------------------------------------------------
# GENERATE BUTTON
# ------------------------------------------------------------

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
        st.session_state.final_data = None
        st.session_state.generation_logs = ""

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

            st.session_state.generated_pptx = (
                result["pptx_path"]
            )

            st.session_state.final_data = (
                result["final_json"]
            )

            st.session_state.generation_logs = (
                result["logo_logs"]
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
# 8. DISPLAY RESULTS
# ============================================================

if st.session_state.final_data is not None:

    st.divider()

    st.subheader("Extracted One-Pager Information")

    with st.expander(
        "View Final Extracted JSON",
        expanded=False
    ):

        st.json(
            st.session_state.final_data
        )

    if st.session_state.generation_logs:

        with st.expander(
            "View Logo Extraction Logs",
            expanded=False
        ):

            st.text(
                st.session_state.generation_logs
            )

    st.divider()

    st.subheader("Download Your One-Pager")

    pptx_path = st.session_state.generated_pptx

    if pptx_path and Path(pptx_path).exists():

        with open(pptx_path, "rb") as file:

            st.download_button(
                label="Download PowerPoint",
                data=file,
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
