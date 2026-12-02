
# ============================================================
# 15. INSERT LOGO INTO PICTURE PLACEHOLDER
#     FIT PROPORTIONALLY WITHOUT CROPPING
# ============================================================

def insert_logo(slide, placeholder_index, logo_path):

    if logo_path is None:

        print(
            f"Picture placeholder {placeholder_index} "
            "left empty."
        )

        return

    if not logo_path.exists():

        print(
            f"Logo file does not exist: {logo_path}"
        )

        return

    target_placeholder = get_picture_placeholder(
        slide,
        placeholder_index
    )

    if target_placeholder is None:
        return

    # --------------------------------------------------------
    # Get the original placeholder dimensions and position
    # --------------------------------------------------------

    box_left = target_placeholder.left
    box_top = target_placeholder.top
    box_width = target_placeholder.width
    box_height = target_placeholder.height

    # --------------------------------------------------------
    # Read original logo dimensions
    # --------------------------------------------------------

    try:

        with Image.open(logo_path) as image:

            image_width, image_height = image.size

    except Exception as exc:

        print(
            f"Unable to read logo dimensions: "
            f"{logo_path} | {exc}"
        )

        return

    if image_width <= 0 or image_height <= 0:

        print(
            f"Invalid image dimensions: {logo_path}"
        )

        return

    # --------------------------------------------------------
    # FIT LOGO INSIDE PLACEHOLDER
    #
    # 90% of available width
    # 82% of available height
    #
    # This maintains the original aspect ratio.
    # --------------------------------------------------------

    horizontal_padding = 0.90
    vertical_padding = 0.82

    available_width = int(
        box_width * horizontal_padding
    )

    available_height = int(
        box_height * vertical_padding
    )

    width_ratio = (
        available_width / image_width
    )

    height_ratio = (
        available_height / image_height
    )

    # Use the smaller ratio to ensure the entire logo fits.
    scale = min(
        width_ratio,
        height_ratio
    )

    fitted_width = int(
        image_width * scale
    )

    fitted_height = int(
        image_height * scale
    )

    # --------------------------------------------------------
    # CENTER LOGO INSIDE PLACEHOLDER
    # --------------------------------------------------------

    picture_left = int(
        box_left + (box_width - fitted_width) / 2
    )

    picture_top = int(
        box_top + (box_height - fitted_height) / 2
    )

    # --------------------------------------------------------
    # Remove the original picture placeholder.
    #
    # This avoids retaining its old image crop settings.
    # --------------------------------------------------------

    placeholder_element = target_placeholder.element

    placeholder_element.getparent().remove(
        placeholder_element
    )

    # --------------------------------------------------------
    # Insert a new picture with calculated dimensions.
    #
    # No cropping and no stretching.
    # --------------------------------------------------------

    slide.shapes.add_picture(
        str(logo_path),
        picture_left,
        picture_top,
        width=fitted_width,
        height=fitted_height
    )

    print(
        f"INSERTED FITTED LOGO\n"
        f"Placeholder: {placeholder_index}\n"
        f"File: {logo_path.name}\n"
        f"Original size: {image_width} x {image_height}\n"
        f"Inserted size: {fitted_width} x {fitted_height}"
    )
    
