"""Uploads listing photos to Cloudinary, and deletes them when a listing is deleted."""
import re

import cloudinary
import cloudinary.uploader
from dotenv import load_dotenv

# Reads CLOUDINARY_URL from backend/.env (cloudinary picks it up by itself).
load_dotenv()


# SPEED: phone photos can be 3-5 MB. Cloudinary shrinks them while uploading
# (max 1200px wide, auto quality), so the feed loads much faster.
SMALL_PHOTO = [{"width": 1200, "crop": "limit", "quality": "auto"}]


def upload_listing_photo(photo_bytes: bytes) -> str:
    result = cloudinary.uploader.upload(
        photo_bytes,
        folder="campusconnect/listings",  # keeps our photos in one folder
        resource_type="image",
        transformation=SMALL_PHOTO,
    )
    return result["secure_url"]


def public_id_from_url(photo_url: str):
    """Cloudinary needs the photo's "public_id" to delete it. We get it from the saved link.

    https://res.cloudinary.com/demo/image/upload/v1732/campusconnect/listings/abc.jpg
                                                 ^ version    ^ public_id         ^ file ending
    gives back "campusconnect/listings/abc". Gives back None if the link looks wrong.
    """
    if not photo_url or "/upload/" not in photo_url:
        return None
    after_upload = photo_url.split("/upload/", 1)[1]
    after_upload = re.sub(r"^v\d+/", "", after_upload)  # drop "v1732/"
    public_id = after_upload.rsplit(".", 1)[0]          # drop ".jpg"
    return public_id or None


def delete_listing_photo(photo_url: str) -> None:
    """Deletes the photo from Cloudinary. Throws if Cloudinary fails (the caller decides what to do)."""
    public_id = public_id_from_url(photo_url)
    if public_id is None:
        return
    cloudinary.uploader.destroy(public_id, resource_type="image")