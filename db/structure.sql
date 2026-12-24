--
-- PostgreSQL database dump
--

\restrict coachnarails

-- Dumped from database version 16.15
-- Dumped by pg_dump version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: client_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.client_status AS ENUM (
    'active',
    'suspended',
    'deactivated'
);


--
-- Name: coach_document_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.coach_document_type AS ENUM (
    'profile_photo',
    'national_id_front',
    'national_id_back',
    'certificate'
);


--
-- Name: coach_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.coach_status AS ENUM (
    'incomplete',
    'pending_review',
    'approved',
    'rejected',
    'suspended',
    'deactivated'
);


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: admins; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.admins (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email character varying NOT NULL,
    password_digest character varying NOT NULL,
    name character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: admin_chat_views; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.admin_chat_views (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    admin_id uuid NOT NULL,
    conversation_id uuid NOT NULL,
    viewed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_addresses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_addresses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    label text DEFAULT 'Home'::text NOT NULL,
    latitude double precision NOT NULL,
    longitude double precision NOT NULL,
    area text,
    street text,
    building text,
    floor text,
    apartment text,
    notes text,
    is_default boolean DEFAULT false NOT NULL,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_children; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_children (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    first_name text NOT NULL,
    date_of_birth date NOT NULL,
    gender text NOT NULL,
    allergies jsonb,
    health_conditions jsonb,
    coach_note text,
    people_of_determination boolean DEFAULT false NOT NULL,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_email_codes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_email_codes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    email text NOT NULL,
    purpose text NOT NULL,
    code_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    consumed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_health_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_health_profiles (
    client_id uuid NOT NULL,
    date_of_birth date,
    gender text,
    height_cm numeric(5,1),
    weight_kg numeric(5,1),
    activity_level text,
    goal text,
    target_weight_kg numeric(5,1),
    allergies jsonb,
    avoided_foods jsonb,
    completed_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_refresh_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_refresh_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    token text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: clients; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.clients (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    phone text NOT NULL,
    password_hash text,
    full_name text NOT NULL,
    status public.client_status DEFAULT 'active'::public.client_status NOT NULL,
    phone_verified_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    email text,
    email_verified_at timestamp with time zone,
    deleted_at timestamp with time zone,
    language text,
    calendar_token text,
    source text DEFAULT 'app'::text NOT NULL,
    invited_by_client_id uuid,
    terms_accepted_at timestamp with time zone,
    CONSTRAINT clients_source_valid CHECK ((source = ANY (ARRAY['app'::text, 'booking_link'::text, 'group_booking'::text]))),
    CONSTRAINT clients_language_valid CHECK ((language = ANY (ARRAY['ar'::text, 'en'::text])))
);


--
-- Name: coach_documents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coach_documents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    coach_id uuid NOT NULL,
    type public.coach_document_type NOT NULL,
    storage_key text NOT NULL,
    original_name text,
    mime_type text NOT NULL,
    size_bytes integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    review_status text DEFAULT 'in_review'::text NOT NULL,
    review_note text,
    reviewed_at timestamp with time zone,
    CONSTRAINT coach_documents_review_status_check CHECK ((review_status = ANY (ARRAY['in_review'::text, 'approved'::text, 'needs_replacement'::text])))
);


--
-- Name: coach_packages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coach_packages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    coach_id uuid NOT NULL,
    name text NOT NULL,
    description text,
    price_piastres integer NOT NULL,
    duration_days integer NOT NULL,
    includes jsonb NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: coach_portion_sizes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coach_portion_sizes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    coach_id uuid NOT NULL,
    "group" text NOT NULL,
    grams_of_macro numeric(6,2) NOT NULL,
    CONSTRAINT coach_portion_sizes_grams_range CHECK (((grams_of_macro > (0)::numeric) AND (grams_of_macro <= (200)::numeric))),
    CONSTRAINT coach_portion_sizes_group_valid CHECK (("group" = ANY (ARRAY['carb'::text, 'protein'::text, 'fat'::text, 'fruit'::text, 'dairy'::text])))
);


--
-- Name: coach_refresh_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coach_refresh_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    coach_id uuid NOT NULL,
    token text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: coach_reviews; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coach_reviews (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subscription_id uuid,
    client_id uuid NOT NULL,
    coach_id uuid NOT NULL,
    rating integer NOT NULL,
    body text,
    status text DEFAULT 'pending'::text NOT NULL,
    hidden_reason text,
    hidden_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    decided_at timestamp with time zone,
    decided_by uuid,
    CONSTRAINT coach_reviews_body_length CHECK (((body IS NULL) OR ((char_length(body) >= 1) AND (char_length(body) <= 1000)))),
    CONSTRAINT coach_reviews_rating_range CHECK (((rating >= 1) AND (rating <= 5))),
    CONSTRAINT coach_reviews_status_valid CHECK ((status = ANY (ARRAY['pending'::text, 'visible'::text, 'rejected'::text, 'hidden'::text])))
);


--
-- Name: coach_status_changes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coach_status_changes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    coach_id uuid NOT NULL,
    admin_id uuid NOT NULL,
    from_status public.coach_status NOT NULL,
    to_status public.coach_status NOT NULL,
    reason text,
    commission_percent numeric(5,2),
    created_at timestamp(6) without time zone NOT NULL
);


--
-- Name: coaches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.coaches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text,
    phone text,
    password_hash text NOT NULL,
    full_name text NOT NULL,
    bio text,
    years_experience integer,
    status public.coach_status DEFAULT 'incomplete'::public.coach_status NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    phone_verified_at timestamp with time zone,
    profile_submitted_at timestamp with time zone,
    reviewed_at timestamp with time zone,
    rejection_reason text,
    average_rating numeric(2,1),
    review_count integer DEFAULT 0 NOT NULL,
    specialties jsonb DEFAULT '[]'::jsonb NOT NULL,
    commission_percent numeric(5,2),
    gender text,
    date_of_birth date,
    notification_prefs jsonb DEFAULT '{"reviews": true, "messages": true, "newClients": true}'::jsonb NOT NULL,
    CONSTRAINT coaches_gender_check CHECK (((gender IS NULL) OR (gender = ANY (ARRAY['male'::text, 'female'::text]))))
);


--
-- Name: conversations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.conversations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subscription_id uuid,
    last_message_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    coach_last_read_at timestamp with time zone,
    kind text DEFAULT 'nutrition'::text NOT NULL,
    client_id uuid,
    provider_id uuid,
    blocked_by_client_at timestamp with time zone,
    blocked_by_staff_at timestamp with time zone,
    blocked_by_staff_id uuid,
    CONSTRAINT conversations_kind_shape CHECK ((((kind = 'nutrition'::text) AND (subscription_id IS NOT NULL)) OR ((kind = 'training'::text) AND (client_id IS NOT NULL) AND (provider_id IS NOT NULL) AND (subscription_id IS NULL)))),
    CONSTRAINT conversations_kind_valid CHECK ((kind = ANY (ARRAY['nutrition'::text, 'training'::text])))
);


--
-- Name: conversation_staff_reads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.conversation_staff_reads (
    conversation_id uuid NOT NULL,
    gym_user_id uuid NOT NULL,
    last_read_at timestamp with time zone NOT NULL
);


--
-- Name: device_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.device_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_type text NOT NULL,
    owner_id uuid NOT NULL,
    token text NOT NULL,
    platform text NOT NULL,
    language text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT device_tokens_language_valid CHECK ((language = ANY (ARRAY['ar'::text, 'en'::text]))),
    CONSTRAINT device_tokens_owner_type_valid CHECK ((owner_type = ANY (ARRAY['client'::text, 'coach'::text, 'provider'::text]))),
    CONSTRAINT device_tokens_platform_valid CHECK ((platform = ANY (ARRAY['ios'::text, 'android'::text])))
);


--
-- Name: foods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.foods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name_ar text NOT NULL,
    name_en text NOT NULL,
    "group" text NOT NULL,
    protein_per_100 numeric(5,2) NOT NULL,
    carbs_per_100 numeric(5,2) NOT NULL,
    fat_per_100 numeric(5,2) NOT NULL,
    weight_basis text NOT NULL,
    household_unit text,
    grams_per_unit numeric(7,2),
    owner_coach_id uuid,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT foods_carbs_range CHECK (((carbs_per_100 >= (0)::numeric) AND (carbs_per_100 <= (100)::numeric))),
    CONSTRAINT foods_fat_range CHECK (((fat_per_100 >= (0)::numeric) AND (fat_per_100 <= (100)::numeric))),
    CONSTRAINT foods_grams_per_unit_positive CHECK (((grams_per_unit IS NULL) OR (grams_per_unit > (0)::numeric))),
    CONSTRAINT foods_group_valid CHECK (("group" = ANY (ARRAY['carb'::text, 'protein'::text, 'fat'::text, 'fruit'::text, 'vegetable'::text, 'dairy'::text, 'free'::text]))),
    CONSTRAINT foods_protein_range CHECK (((protein_per_100 >= (0)::numeric) AND (protein_per_100 <= (100)::numeric))),
    CONSTRAINT foods_weight_basis_valid CHECK ((weight_basis = ANY (ARRAY['cooked'::text, 'raw'::text, 'as_is'::text])))
);


--
-- Name: messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    conversation_id uuid NOT NULL,
    sender_type text NOT NULL,
    sender_id uuid NOT NULL,
    body text,
    attachment_key text,
    attachment_mime text,
    client_ref uuid,
    sent_at timestamp with time zone DEFAULT now() NOT NULL,
    read_at timestamp with time zone,
    hidden_at timestamp with time zone,
    CONSTRAINT messages_body_length CHECK (((body IS NULL) OR ((char_length(body) >= 1) AND (char_length(body) <= 2000)))),
    CONSTRAINT messages_body_or_attachment CHECK (((body IS NOT NULL) OR (attachment_key IS NOT NULL))),
    CONSTRAINT messages_sender_type_valid CHECK ((sender_type = ANY (ARRAY['client'::text, 'coach'::text, 'staff'::text])))
);


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    recipient_type text NOT NULL,
    recipient_id uuid NOT NULL,
    type text NOT NULL,
    title text NOT NULL,
    body text NOT NULL,
    data jsonb DEFAULT '{}'::jsonb NOT NULL,
    read_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    title_en text,
    body_en text
);


--
-- Name: outbox_messages; Type: TABLE; Schema: public; Owner: -
--

-- No `whatsapp` kind since Node migration 0124 (its rows were deleted there, a one-off approved by the owner 2026-12-23).
CREATE TABLE public.outbox_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    payload jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    published_at timestamp with time zone,
    processed_at timestamp with time zone,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text,
    failed_at timestamp with time zone,
    CONSTRAINT outbox_messages_kind_valid CHECK ((kind = ANY (ARRAY['push'::text, 'email'::text, 'notify'::text, 'code'::text])))
);


--
-- Name: payment_refunds; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment_refunds (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    payment_id uuid NOT NULL,
    amount_piastres integer NOT NULL,
    reason text NOT NULL,
    admin_user_id uuid NOT NULL,
    provider_ref text,
    provider_details jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT payment_refunds_amount_positive CHECK ((amount_piastres > 0))
);


--
-- Name: payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    purpose text NOT NULL,
    subscription_id uuid,
    order_id uuid,
    amount_piastres integer NOT NULL,
    provider text NOT NULL,
    method text,
    provider_ref text,
    status text NOT NULL,
    paid_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    failure_reason text,
    provider_intention_id text,
    provider_order_id text,
    checkout_url text,
    card_brand text,
    card_last4 text,
    provider_paid_at timestamp with time zone,
    provider_details jsonb,
    refund_needed_at timestamp with time zone,
    possible_double_of uuid,
    revived_at timestamp with time zone,
    group_purchase_id uuid,
    CONSTRAINT payments_amount_positive CHECK ((amount_piastres > 0)),
    CONSTRAINT payments_group_has_id CHECK (((purpose <> 'group'::text) OR (group_purchase_id IS NOT NULL))),
    CONSTRAINT payments_purpose_valid CHECK ((purpose = ANY (ARRAY['subscription'::text, 'order'::text, 'group'::text]))),
    CONSTRAINT payments_status_valid CHECK ((status = ANY (ARRAY['pending'::text, 'paid'::text, 'failed'::text, 'refunded'::text]))),
    CONSTRAINT payments_subscription_has_id CHECK (((purpose <> 'subscription'::text) OR (subscription_id IS NOT NULL)))
);


--
-- Name: phone_verifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.phone_verifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    phone text NOT NULL,
    code_hash text NOT NULL,
    purpose text DEFAULT 'signup'::text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    consumed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    account_type text DEFAULT 'coach'::text NOT NULL,
    provider_ref text
);


--
-- Name: plan_meal_components; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plan_meal_components (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plan_meal_id uuid NOT NULL,
    "position" integer NOT NULL,
    food_id uuid,
    quantity numeric(7,2),
    unit text,
    preparation text,
    free_text text,
    kind text NOT NULL,
    macro text,
    macro_grams numeric(7,2),
    portion_group text,
    portion_count numeric(5,2),
    import_flag text,
    CONSTRAINT plan_meal_components_import_flag_len CHECK (((import_flag IS NULL) OR (char_length(import_flag) <= 300))),
    CONSTRAINT plan_meal_components_kind_valid CHECK ((kind = ANY (ARRAY['food'::text, 'macro'::text, 'portion'::text, 'text'::text]))),
    CONSTRAINT plan_meal_components_macro_grams_positive CHECK (((macro_grams IS NULL) OR (macro_grams > (0)::numeric))),
    CONSTRAINT plan_meal_components_macro_valid CHECK (((macro IS NULL) OR (macro = ANY (ARRAY['protein'::text, 'carbs'::text, 'fat'::text])))),
    CONSTRAINT plan_meal_components_portion_count_range CHECK (((portion_count IS NULL) OR ((portion_count > (0)::numeric) AND (portion_count <= (20)::numeric)))),
    CONSTRAINT plan_meal_components_portion_group_valid CHECK (((portion_group IS NULL) OR (portion_group = ANY (ARRAY['carb'::text, 'protein'::text, 'fat'::text, 'fruit'::text, 'dairy'::text, 'vegetable'::text])))),
    CONSTRAINT plan_meal_components_quantity_positive CHECK (((quantity IS NULL) OR (quantity > (0)::numeric))),
    CONSTRAINT plan_meal_components_shape CHECK ((((kind = 'food'::text) AND (food_id IS NOT NULL) AND (quantity IS NOT NULL) AND (unit IS NOT NULL) AND (macro IS NULL) AND (macro_grams IS NULL) AND (portion_group IS NULL) AND (portion_count IS NULL) AND (free_text IS NULL)) OR ((kind = 'macro'::text) AND (macro IS NOT NULL) AND (macro_grams IS NOT NULL) AND (food_id IS NULL) AND (quantity IS NULL) AND (unit IS NULL) AND (preparation IS NULL) AND (portion_group IS NULL) AND (portion_count IS NULL) AND (free_text IS NULL)) OR ((kind = 'portion'::text) AND (portion_group IS NOT NULL) AND (portion_count IS NOT NULL) AND (macro IS NULL) AND (food_id IS NULL) AND (quantity IS NULL) AND (unit IS NULL) AND (preparation IS NULL) AND (free_text IS NULL)) OR ((kind = 'text'::text) AND (free_text IS NOT NULL) AND (food_id IS NULL) AND (quantity IS NULL) AND (unit IS NULL) AND (preparation IS NULL) AND (macro IS NULL) AND (macro_grams IS NULL) AND (portion_group IS NULL) AND (portion_count IS NULL))))
);


--
-- Name: plan_meals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plan_meals (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plan_option_id uuid NOT NULL,
    slot text,
    "position" integer NOT NULL,
    title text NOT NULL,
    notes text,
    CONSTRAINT plan_meals_slot_valid CHECK (((slot IS NULL) OR (slot = ANY (ARRAY['breakfast'::text, 'lunch'::text, 'dinner'::text, 'snack'::text]))))
);


--
-- Name: plan_options; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plan_options (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plan_id uuid NOT NULL,
    "position" integer NOT NULL,
    label text NOT NULL,
    notes text
);


--
-- Name: plans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plans (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subscription_id uuid NOT NULL,
    version integer NOT NULL,
    status text NOT NULL,
    notes text,
    published_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    source_pdf_key text,
    source_pdf_fingerprint text,
    pdf_outdated boolean DEFAULT false NOT NULL,
    CONSTRAINT plans_pdf_outdated_needs_key CHECK (((NOT pdf_outdated) OR (source_pdf_key IS NOT NULL))),
    CONSTRAINT plans_status_valid CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'replaced'::text])))
);


--
-- Name: promo_code_clients; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.promo_code_clients (
    promo_code_id uuid NOT NULL,
    client_id uuid NOT NULL
);


--
-- Name: promo_codes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.promo_codes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code text NOT NULL,
    kind text NOT NULL,
    value integer NOT NULL,
    max_discount_piastres integer,
    funded_by text NOT NULL,
    created_by_admin_id uuid,
    coach_id uuid,
    restrict_coach_id uuid,
    restrict_package_id uuid,
    min_price_piastres integer,
    min_duration_days integer,
    max_duration_days integer,
    new_patients_only boolean DEFAULT false NOT NULL,
    starts_at timestamp with time zone,
    ends_at timestamp with time zone,
    max_uses integer,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    max_uses_per_client integer DEFAULT 1,
    applies_to text DEFAULT 'nutrition'::text NOT NULL,
    CONSTRAINT promo_codes_applies_to_valid CHECK ((applies_to = ANY (ARRAY['nutrition'::text, 'training'::text, 'all'::text]))),
    CONSTRAINT promo_codes_code_format CHECK ((code ~ '^[A-Z0-9]{3,20}$'::text)),
    CONSTRAINT promo_codes_fixed_min CHECK (((kind <> 'fixed'::text) OR (value >= 100))),
    CONSTRAINT promo_codes_funded_by_valid CHECK ((funded_by = ANY (ARRAY['platform'::text, 'coach'::text]))),
    CONSTRAINT promo_codes_kind_valid CHECK ((kind = ANY (ARRAY['percent'::text, 'fixed'::text]))),
    CONSTRAINT promo_codes_max_uses_per_client_positive CHECK (((max_uses_per_client IS NULL) OR (max_uses_per_client > 0))),
    CONSTRAINT promo_codes_percent_range CHECK (((kind <> 'percent'::text) OR ((value >= 1) AND (value <= 99))))
);


--
-- Name: questionnaire_answers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questionnaire_answers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subscription_id uuid NOT NULL,
    question_id uuid NOT NULL,
    answer jsonb NOT NULL,
    photo_storage_key text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: questionnaire_draft_answers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questionnaire_draft_answers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    draft_id uuid NOT NULL,
    question_id uuid NOT NULL,
    answer jsonb NOT NULL,
    photo_storage_key text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: questionnaire_drafts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questionnaire_drafts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    coach_id uuid NOT NULL,
    package_id uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: questionnaire_questions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questionnaire_questions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    questionnaire_id uuid NOT NULL,
    "position" integer NOT NULL,
    type text NOT NULL,
    label text NOT NULL,
    options jsonb,
    required boolean DEFAULT true NOT NULL,
    is_archived boolean DEFAULT false NOT NULL
);


--
-- Name: questionnaires; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questionnaires (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    coach_id uuid NOT NULL,
    title text NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: review_photos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.review_photos (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    review_id uuid NOT NULL,
    kind text NOT NULL,
    storage_key text NOT NULL,
    consent_given_at timestamp with time zone NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    CONSTRAINT review_photos_kind_valid CHECK ((kind = ANY (ARRAY['before'::text, 'after'::text]))),
    CONSTRAINT review_photos_status_valid CHECK ((status = ANY (ARRAY['pending'::text, 'visible'::text, 'rejected'::text, 'hidden'::text])))
);


--
-- Name: subscriptions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.subscriptions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    coach_id uuid,
    package_id uuid,
    status text NOT NULL,
    price_piastres integer NOT NULL,
    commission_percent numeric(5,2) NOT NULL,
    commission_piastres integer NOT NULL,
    starts_at timestamp with time zone NOT NULL,
    ends_at timestamp with time zone NOT NULL,
    questionnaire_submitted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    promo_code_id uuid,
    discount_piastres integer DEFAULT 0 NOT NULL,
    partner_type text DEFAULT 'coach'::text NOT NULL,
    provider_id uuid,
    provider_package_id uuid,
    sessions_total integer,
    sessions_used integer DEFAULT 0 NOT NULL,
    schedule_hold boolean DEFAULT false NOT NULL,
    child_id uuid,
    sport_id uuid,
    group_purchase_id uuid,
    source text DEFAULT 'app'::text NOT NULL,
    CONSTRAINT subscriptions_source_valid CHECK ((source = ANY (ARRAY['app'::text, 'booking_link'::text])))
);


--
-- Name: water_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.water_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    log_date date NOT NULL,
    amount_ml integer NOT NULL,
    logged_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: weight_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.weight_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    weight_kg numeric(5,1) NOT NULL,
    logged_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: admin_chat_views admin_chat_views_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_chat_views
    ADD CONSTRAINT admin_chat_views_pkey PRIMARY KEY (id);


--
-- Name: admins admins_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admins
    ADD CONSTRAINT admins_pkey PRIMARY KEY (id);


--
-- Name: client_addresses client_addresses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_addresses
    ADD CONSTRAINT client_addresses_pkey PRIMARY KEY (id);


--
-- Name: client_children client_children_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_children
    ADD CONSTRAINT client_children_pkey PRIMARY KEY (id);


--
-- Name: client_email_codes client_email_codes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_email_codes
    ADD CONSTRAINT client_email_codes_pkey PRIMARY KEY (id);


--
-- Name: client_health_profiles client_health_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_health_profiles
    ADD CONSTRAINT client_health_profiles_pkey PRIMARY KEY (client_id);


--
-- Name: client_refresh_tokens client_refresh_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_refresh_tokens
    ADD CONSTRAINT client_refresh_tokens_pkey PRIMARY KEY (id);


--
-- Name: client_refresh_tokens client_refresh_tokens_token_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_refresh_tokens
    ADD CONSTRAINT client_refresh_tokens_token_unique UNIQUE (token);


--
-- Name: clients clients_email_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_email_unique UNIQUE (email);


--
-- Name: clients clients_phone_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_phone_unique UNIQUE (phone);


--
-- Name: clients clients_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_pkey PRIMARY KEY (id);
-- The client's private calendar link, looked up by its secret (Node migration 0122).
CREATE UNIQUE INDEX clients_calendar_token_idx ON public.clients USING btree (calendar_token) WHERE (calendar_token IS NOT NULL);


--
-- Name: coach_documents coach_documents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_documents
    ADD CONSTRAINT coach_documents_pkey PRIMARY KEY (id);


--
-- Name: coach_packages coach_packages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_packages
    ADD CONSTRAINT coach_packages_pkey PRIMARY KEY (id);


--
-- Name: coach_portion_sizes coach_portion_sizes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_portion_sizes
    ADD CONSTRAINT coach_portion_sizes_pkey PRIMARY KEY (id);


--
-- Name: coach_refresh_tokens coach_refresh_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_refresh_tokens
    ADD CONSTRAINT coach_refresh_tokens_pkey PRIMARY KEY (id);


--
-- Name: coach_refresh_tokens coach_refresh_tokens_token_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_refresh_tokens
    ADD CONSTRAINT coach_refresh_tokens_token_unique UNIQUE (token);


--
-- Name: coach_reviews coach_reviews_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_reviews
    ADD CONSTRAINT coach_reviews_pkey PRIMARY KEY (id);


--
-- Name: coach_status_changes coach_status_changes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_status_changes
    ADD CONSTRAINT coach_status_changes_pkey PRIMARY KEY (id);


--
-- Name: coaches coaches_email_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coaches
    ADD CONSTRAINT coaches_email_unique UNIQUE (email);


--
-- Name: coaches coaches_phone_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coaches
    ADD CONSTRAINT coaches_phone_unique UNIQUE (phone);


--
-- Name: coaches coaches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coaches
    ADD CONSTRAINT coaches_pkey PRIMARY KEY (id);


--
-- Name: conversation_staff_reads conversation_staff_reads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_staff_reads
    ADD CONSTRAINT conversation_staff_reads_pkey PRIMARY KEY (conversation_id, gym_user_id);


--
-- Name: conversations conversations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversations
    ADD CONSTRAINT conversations_pkey PRIMARY KEY (id);


--
-- Name: conversations conversations_subscription_id_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversations
    ADD CONSTRAINT conversations_subscription_id_unique UNIQUE (subscription_id);


--
-- Name: device_tokens device_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.device_tokens
    ADD CONSTRAINT device_tokens_pkey PRIMARY KEY (id);


--
-- Name: device_tokens device_tokens_token_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.device_tokens
    ADD CONSTRAINT device_tokens_token_unique UNIQUE (token);


--
-- Name: foods foods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.foods
    ADD CONSTRAINT foods_pkey PRIMARY KEY (id);


--
-- Name: messages messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.messages
    ADD CONSTRAINT messages_pkey PRIMARY KEY (id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: outbox_messages outbox_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.outbox_messages
    ADD CONSTRAINT outbox_messages_pkey PRIMARY KEY (id);


--
-- Name: payment_refunds payment_refunds_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_refunds
    ADD CONSTRAINT payment_refunds_pkey PRIMARY KEY (id);


--
-- Name: payments payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_pkey PRIMARY KEY (id);


--
-- Name: phone_verifications phone_verifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.phone_verifications
    ADD CONSTRAINT phone_verifications_pkey PRIMARY KEY (id);


--
-- Name: plan_meal_components plan_meal_components_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_meal_components
    ADD CONSTRAINT plan_meal_components_pkey PRIMARY KEY (id);


--
-- Name: plan_meals plan_meals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_meals
    ADD CONSTRAINT plan_meals_pkey PRIMARY KEY (id);


--
-- Name: plan_options plan_options_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_options
    ADD CONSTRAINT plan_options_pkey PRIMARY KEY (id);


--
-- Name: plans plans_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plans
    ADD CONSTRAINT plans_pkey PRIMARY KEY (id);


--
-- Name: promo_code_clients promo_code_clients_promo_code_id_client_id_pk; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_code_clients
    ADD CONSTRAINT promo_code_clients_promo_code_id_client_id_pk PRIMARY KEY (promo_code_id, client_id);


--
-- Name: promo_codes promo_codes_code_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_codes
    ADD CONSTRAINT promo_codes_code_unique UNIQUE (code);


--
-- Name: promo_codes promo_codes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_codes
    ADD CONSTRAINT promo_codes_pkey PRIMARY KEY (id);


--
-- Name: questionnaire_answers questionnaire_answers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_answers
    ADD CONSTRAINT questionnaire_answers_pkey PRIMARY KEY (id);


--
-- Name: questionnaire_draft_answers questionnaire_draft_answers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_draft_answers
    ADD CONSTRAINT questionnaire_draft_answers_pkey PRIMARY KEY (id);


--
-- Name: questionnaire_drafts questionnaire_drafts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_drafts
    ADD CONSTRAINT questionnaire_drafts_pkey PRIMARY KEY (id);


--
-- Name: questionnaire_questions questionnaire_questions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_questions
    ADD CONSTRAINT questionnaire_questions_pkey PRIMARY KEY (id);


--
-- Name: questionnaires questionnaires_coach_id_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaires
    ADD CONSTRAINT questionnaires_coach_id_unique UNIQUE (coach_id);


--
-- Name: questionnaires questionnaires_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaires
    ADD CONSTRAINT questionnaires_pkey PRIMARY KEY (id);


--
-- Name: review_photos review_photos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review_photos
    ADD CONSTRAINT review_photos_pkey PRIMARY KEY (id);


--
-- Name: subscriptions subscriptions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_pkey PRIMARY KEY (id);


--
-- Name: water_logs water_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.water_logs
    ADD CONSTRAINT water_logs_pkey PRIMARY KEY (id);


--
-- Name: weight_logs weight_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.weight_logs
    ADD CONSTRAINT weight_logs_pkey PRIMARY KEY (id);


--
-- Name: client_addresses_one_default_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX client_addresses_one_default_idx ON public.client_addresses USING btree (client_id) WHERE (is_default AND (deleted_at IS NULL));


--
-- Name: client_children_client_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX client_children_client_idx ON public.client_children USING btree (client_id) WHERE (deleted_at IS NULL);


--
-- Name: client_email_codes_client_purpose_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX client_email_codes_client_purpose_idx ON public.client_email_codes USING btree (client_id, purpose);


--
-- Name: coach_documents_single_instance_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX coach_documents_single_instance_idx ON public.coach_documents USING btree (coach_id, type) WHERE (type <> 'certificate'::public.coach_document_type);


--
-- Name: coach_packages_coach_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX coach_packages_coach_active_idx ON public.coach_packages USING btree (coach_id, is_active);


--
-- Name: coach_portion_sizes_coach_group; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX coach_portion_sizes_coach_group ON public.coach_portion_sizes USING btree (coach_id, "group");


--
-- Name: coach_reviews_coach_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX coach_reviews_coach_status_idx ON public.coach_reviews USING btree (coach_id, status);


--
-- Name: coach_reviews_subscription_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX coach_reviews_subscription_unique ON public.coach_reviews USING btree (subscription_id) WHERE ((subscription_id IS NOT NULL) AND (status <> 'rejected'::text));


--
-- Name: device_tokens_owner_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX device_tokens_owner_idx ON public.device_tokens USING btree (owner_type, owner_id);


--
-- Name: foods_group_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX foods_group_active_idx ON public.foods USING btree ("group", is_active);


--
-- Name: foods_owner_coach_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX foods_owner_coach_idx ON public.foods USING btree (owner_coach_id);


--
-- Name: conversations_training_client_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX conversations_training_client_provider ON public.conversations USING btree (client_id, provider_id) WHERE (kind = 'training'::text);


--
-- Name: admin_chat_views_conversation_viewed_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX admin_chat_views_conversation_viewed_idx ON public.admin_chat_views USING btree (conversation_id, viewed_at DESC);


--
-- Name: index_admins_on_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_admins_on_email ON public.admins USING btree (email);


--
-- Name: index_coach_status_changes_on_coach_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_coach_status_changes_on_coach_id ON public.coach_status_changes USING btree (coach_id);


--
-- Name: messages_conversation_client_ref; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX messages_conversation_client_ref ON public.messages USING btree (conversation_id, client_ref) WHERE (client_ref IS NOT NULL);


--
-- Name: messages_conversation_sent_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX messages_conversation_sent_idx ON public.messages USING btree (conversation_id, sent_at, id);


--
-- Name: notifications_recipient_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notifications_recipient_idx ON public.notifications USING btree (recipient_type, recipient_id, created_at);


--
-- Name: outbox_messages_unpublished_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX outbox_messages_unpublished_idx ON public.outbox_messages USING btree (published_at) WHERE (published_at IS NULL);


--
-- Name: payment_refunds_payment_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payment_refunds_payment_idx ON public.payment_refunds USING btree (payment_id);


--
-- Name: payments_client_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payments_client_idx ON public.payments USING btree (client_id);


--
-- Name: payments_provider_ref_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX payments_provider_ref_unique ON public.payments USING btree (provider, provider_ref) WHERE (provider_ref IS NOT NULL);


--
-- Name: payments_subscription_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX payments_subscription_unique ON public.payments USING btree (subscription_id);


--
-- Name: phone_verifications_phone_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX phone_verifications_phone_idx ON public.phone_verifications USING btree (phone);


--
-- Name: plan_meal_components_meal_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX plan_meal_components_meal_idx ON public.plan_meal_components USING btree (plan_meal_id);


--
-- Name: plan_meals_option_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX plan_meals_option_idx ON public.plan_meals USING btree (plan_option_id);


--
-- Name: plan_options_plan_position; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX plan_options_plan_position ON public.plan_options USING btree (plan_id, "position");


--
-- Name: plans_one_published; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX plans_one_published ON public.plans USING btree (subscription_id) WHERE (status = 'published'::text);


--
-- Name: plans_subscription_version; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX plans_subscription_version ON public.plans USING btree (subscription_id, version);


--
-- Name: promo_code_clients_client_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX promo_code_clients_client_idx ON public.promo_code_clients USING btree (client_id);


--
-- Name: questionnaire_answers_one_per_question; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX questionnaire_answers_one_per_question ON public.questionnaire_answers USING btree (subscription_id, question_id);


--
-- Name: questionnaire_draft_answers_one_per_question; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX questionnaire_draft_answers_one_per_question ON public.questionnaire_draft_answers USING btree (draft_id, question_id);


--
-- Name: questionnaire_drafts_client_coach_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX questionnaire_drafts_client_coach_unique ON public.questionnaire_drafts USING btree (client_id, coach_id);


--
-- Name: questionnaire_questions_order_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX questionnaire_questions_order_idx ON public.questionnaire_questions USING btree (questionnaire_id, "position");


--
-- Name: review_photos_review_kind_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX review_photos_review_kind_unique ON public.review_photos USING btree (review_id, kind);


--
-- Name: review_photos_review_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX review_photos_review_status_idx ON public.review_photos USING btree (review_id, status);


--
-- Name: subscriptions_client_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX subscriptions_client_idx ON public.subscriptions USING btree (client_id);


--
-- Name: subscriptions_child_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX subscriptions_child_idx ON public.subscriptions USING btree (child_id) WHERE (child_id IS NOT NULL);


--
-- Name: subscriptions_coach_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX subscriptions_coach_idx ON public.subscriptions USING btree (coach_id);


--
-- Name: subscriptions_training_provider_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX subscriptions_training_provider_idx ON public.subscriptions USING btree (provider_id) WHERE ((partner_type)::text = 'training'::text);


--
-- Name: subscriptions_one_current; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX subscriptions_one_current ON public.subscriptions USING btree (client_id, partner_type) WHERE ((status <> ALL (ARRAY['ended'::text, 'cancelled'::text, 'payment_failed'::text])) AND (partner_type <> 'training'::text));


--
-- Name: subscriptions_promo_code_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX subscriptions_promo_code_idx ON public.subscriptions USING btree (promo_code_id);


--
-- Name: water_logs_client_day_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX water_logs_client_day_idx ON public.water_logs USING btree (client_id, log_date);


--
-- Name: weight_logs_client_time_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX weight_logs_client_time_idx ON public.weight_logs USING btree (client_id, logged_at);


--
-- Name: client_addresses client_addresses_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_addresses
    ADD CONSTRAINT client_addresses_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_children client_children_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_children
    ADD CONSTRAINT client_children_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_email_codes client_email_codes_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_email_codes
    ADD CONSTRAINT client_email_codes_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_health_profiles client_health_profiles_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_health_profiles
    ADD CONSTRAINT client_health_profiles_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_refresh_tokens client_refresh_tokens_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_refresh_tokens
    ADD CONSTRAINT client_refresh_tokens_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: coach_documents coach_documents_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_documents
    ADD CONSTRAINT coach_documents_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: coach_packages coach_packages_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_packages
    ADD CONSTRAINT coach_packages_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: coach_portion_sizes coach_portion_sizes_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_portion_sizes
    ADD CONSTRAINT coach_portion_sizes_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: coach_refresh_tokens coach_refresh_tokens_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_refresh_tokens
    ADD CONSTRAINT coach_refresh_tokens_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: coach_reviews coach_reviews_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_reviews
    ADD CONSTRAINT coach_reviews_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id);


--
-- Name: coach_reviews coach_reviews_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_reviews
    ADD CONSTRAINT coach_reviews_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: coach_reviews coach_reviews_subscription_id_subscriptions_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_reviews
    ADD CONSTRAINT coach_reviews_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE SET NULL;


--
-- Name: admin_chat_views admin_chat_views_admin_id_admins_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_chat_views
    ADD CONSTRAINT admin_chat_views_admin_id_admins_id_fk FOREIGN KEY (admin_id) REFERENCES public.admins(id);


--
-- Name: admin_chat_views admin_chat_views_conversation_id_conversations_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_chat_views
    ADD CONSTRAINT admin_chat_views_conversation_id_conversations_id_fk FOREIGN KEY (conversation_id) REFERENCES public.conversations(id) ON DELETE CASCADE;


--
-- Name: coach_status_changes coach_status_changes_admin_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_status_changes
    ADD CONSTRAINT coach_status_changes_admin_id_fk FOREIGN KEY (admin_id) REFERENCES public.admins(id);


--
-- Name: coach_status_changes coach_status_changes_coach_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.coach_status_changes
    ADD CONSTRAINT coach_status_changes_coach_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: conversation_staff_reads conversation_staff_reads_conversation_id_conversations_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_staff_reads
    ADD CONSTRAINT conversation_staff_reads_conversation_id_conversations_id_fk FOREIGN KEY (conversation_id) REFERENCES public.conversations(id) ON DELETE CASCADE;


--
-- Name: conversation_staff_reads conversation_staff_reads_gym_user_id_gym_users_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--



--
-- Name: conversations conversations_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversations
    ADD CONSTRAINT conversations_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: conversations conversations_provider_id_providers_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--



--
-- Name: conversations conversations_subscription_id_subscriptions_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversations
    ADD CONSTRAINT conversations_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE CASCADE;


--
-- Name: foods foods_owner_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.foods
    ADD CONSTRAINT foods_owner_coach_id_coaches_id_fk FOREIGN KEY (owner_coach_id) REFERENCES public.coaches(id) ON DELETE SET NULL;


--
-- Name: messages messages_conversation_id_conversations_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.messages
    ADD CONSTRAINT messages_conversation_id_conversations_id_fk FOREIGN KEY (conversation_id) REFERENCES public.conversations(id) ON DELETE CASCADE;


--
-- Name: payment_refunds payment_refunds_admin_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_refunds
    ADD CONSTRAINT payment_refunds_admin_user_id_fkey FOREIGN KEY (admin_user_id) REFERENCES public.admins(id);


--
-- Name: payment_refunds payment_refunds_payment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_refunds
    ADD CONSTRAINT payment_refunds_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES public.payments(id);


--
-- Name: payments payments_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: payments payments_possible_double_of_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_possible_double_of_fkey FOREIGN KEY (possible_double_of) REFERENCES public.payments(id) ON DELETE SET NULL;


--
-- Name: payments payments_subscription_id_subscriptions_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE CASCADE;


--
-- Name: plan_meal_components plan_meal_components_food_id_foods_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_meal_components
    ADD CONSTRAINT plan_meal_components_food_id_foods_id_fk FOREIGN KEY (food_id) REFERENCES public.foods(id) ON DELETE RESTRICT;


--
-- Name: plan_meal_components plan_meal_components_plan_meal_id_plan_meals_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_meal_components
    ADD CONSTRAINT plan_meal_components_plan_meal_id_plan_meals_id_fk FOREIGN KEY (plan_meal_id) REFERENCES public.plan_meals(id) ON DELETE CASCADE;


--
-- Name: plan_meals plan_meals_plan_option_id_plan_options_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_meals
    ADD CONSTRAINT plan_meals_plan_option_id_plan_options_id_fk FOREIGN KEY (plan_option_id) REFERENCES public.plan_options(id) ON DELETE CASCADE;


--
-- Name: plan_options plan_options_plan_id_plans_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_options
    ADD CONSTRAINT plan_options_plan_id_plans_id_fk FOREIGN KEY (plan_id) REFERENCES public.plans(id) ON DELETE CASCADE;


--
-- Name: plans plans_subscription_id_subscriptions_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plans
    ADD CONSTRAINT plans_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE CASCADE;


--
-- Name: promo_code_clients promo_code_clients_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_code_clients
    ADD CONSTRAINT promo_code_clients_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: promo_code_clients promo_code_clients_promo_code_id_promo_codes_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_code_clients
    ADD CONSTRAINT promo_code_clients_promo_code_id_promo_codes_id_fk FOREIGN KEY (promo_code_id) REFERENCES public.promo_codes(id) ON DELETE CASCADE;


--
-- Name: promo_codes promo_codes_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_codes
    ADD CONSTRAINT promo_codes_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id);


--
-- Name: promo_codes promo_codes_created_by_admin_id_admins_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_codes
    ADD CONSTRAINT promo_codes_created_by_admin_id_admins_id_fk FOREIGN KEY (created_by_admin_id) REFERENCES public.admins(id);


--
-- Name: promo_codes promo_codes_restrict_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_codes
    ADD CONSTRAINT promo_codes_restrict_coach_id_coaches_id_fk FOREIGN KEY (restrict_coach_id) REFERENCES public.coaches(id);


--
-- Name: promo_codes promo_codes_restrict_package_id_coach_packages_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.promo_codes
    ADD CONSTRAINT promo_codes_restrict_package_id_coach_packages_id_fk FOREIGN KEY (restrict_package_id) REFERENCES public.coach_packages(id);


--
-- Name: questionnaire_drafts qd_coach_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_drafts
    ADD CONSTRAINT qd_coach_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: questionnaire_drafts qd_package_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_drafts
    ADD CONSTRAINT qd_package_id_fk FOREIGN KEY (package_id) REFERENCES public.coach_packages(id) ON DELETE SET NULL;


--
-- Name: questionnaire_draft_answers qda_draft_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_draft_answers
    ADD CONSTRAINT qda_draft_id_fk FOREIGN KEY (draft_id) REFERENCES public.questionnaire_drafts(id) ON DELETE CASCADE;


--
-- Name: questionnaire_draft_answers qda_question_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_draft_answers
    ADD CONSTRAINT qda_question_id_fk FOREIGN KEY (question_id) REFERENCES public.questionnaire_questions(id) ON DELETE CASCADE;


--
-- Name: questionnaire_answers questionnaire_answers_question_id_questionnaire_questions_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_answers
    ADD CONSTRAINT questionnaire_answers_question_id_questionnaire_questions_id_fk FOREIGN KEY (question_id) REFERENCES public.questionnaire_questions(id) ON DELETE RESTRICT;


--
-- Name: questionnaire_answers questionnaire_answers_subscription_id_subscriptions_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_answers
    ADD CONSTRAINT questionnaire_answers_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE CASCADE;


--
-- Name: questionnaire_drafts questionnaire_drafts_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_drafts
    ADD CONSTRAINT questionnaire_drafts_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: questionnaire_questions questionnaire_questions_questionnaire_id_questionnaires_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaire_questions
    ADD CONSTRAINT questionnaire_questions_questionnaire_id_questionnaires_id_fk FOREIGN KEY (questionnaire_id) REFERENCES public.questionnaires(id) ON DELETE CASCADE;


--
-- Name: questionnaires questionnaires_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questionnaires
    ADD CONSTRAINT questionnaires_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id) ON DELETE CASCADE;


--
-- Name: review_photos review_photos_review_id_coach_reviews_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review_photos
    ADD CONSTRAINT review_photos_review_id_coach_reviews_id_fk FOREIGN KEY (review_id) REFERENCES public.coach_reviews(id) ON DELETE CASCADE;


--
-- Name: subscriptions subscriptions_child_id_client_children_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_child_id_client_children_id_fk FOREIGN KEY (child_id) REFERENCES public.client_children(id);


--
-- Name: subscriptions subscriptions_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: subscriptions subscriptions_coach_id_coaches_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_coach_id_coaches_id_fk FOREIGN KEY (coach_id) REFERENCES public.coaches(id);


--
-- Name: subscriptions subscriptions_package_id_coach_packages_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_package_id_coach_packages_id_fk FOREIGN KEY (package_id) REFERENCES public.coach_packages(id);


--
-- Name: subscriptions subscriptions_promo_code_id_promo_codes_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_promo_code_id_promo_codes_id_fk FOREIGN KEY (promo_code_id) REFERENCES public.promo_codes(id);


--
-- Name: water_logs water_logs_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.water_logs
    ADD CONSTRAINT water_logs_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: weight_logs weight_logs_client_id_clients_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.weight_logs
    ADD CONSTRAINT weight_logs_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- PostgreSQL database dump complete
--

\unrestrict coachnarails


--
-- Rails-owned (training): the `providers` tables are owned by CoachNa_training_api and shared here
-- so the admin can approve gyms and set commission. Hand-added (this repo has no migrations).
--

CREATE TABLE public.providers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind character varying DEFAULT 'gym'::character varying NOT NULL,
    name character varying NOT NULL,
    cancel_free_hours integer DEFAULT 24 NOT NULL CONSTRAINT providers_cancel_free_hours_valid CHECK ((cancel_free_hours = ANY (ARRAY[6, 12, 24]))),
    late_switch boolean DEFAULT true NOT NULL,
    late_cancel_returns boolean DEFAULT false NOT NULL,
    status character varying DEFAULT 'incomplete'::character varying NOT NULL,
    commission_percent numeric(5,2),
    rejection_reason text,
    reviewed_at timestamp(6) without time zone,
    profile_submitted_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    audience character varying DEFAULT 'mixed' NOT NULL,
    audiences text[] DEFAULT '{mixed,women,men,kids}'::text[] NOT NULL,
    people_of_determination boolean DEFAULT false NOT NULL,
    single_group_price_piastres integer,
    deletion_requested_at timestamp with time zone,
    single_private_price_piastres integer,
    about text,
    social_links jsonb DEFAULT '{}'::jsonb NOT NULL,
    show_coaches boolean DEFAULT true NOT NULL,
    children_other_gender_max_age integer CONSTRAINT providers_children_other_gender_max_age_check CHECK (((children_other_gender_max_age >= 1) AND (children_other_gender_max_age <= 12))),
    schedule_by text DEFAULT 'coach'::text NOT NULL CONSTRAINT providers_schedule_by_valid CHECK ((schedule_by = ANY (ARRAY['coach'::text, 'branch'::text, 'academy'::text]))),
    packages_by text DEFAULT 'academy'::text NOT NULL CONSTRAINT providers_packages_by_valid CHECK ((packages_by = ANY (ARRAY['academy'::text, 'branch'::text]))),
    link_slug text CONSTRAINT providers_link_slug_valid CHECK ((link_slug ~ '^[a-z0-9-]{3,60}$'::text)),
    CONSTRAINT providers_about_length CHECK (((about IS NULL) OR ((char_length(about) >= 1) AND (char_length(about) <= 1000)))),
    CONSTRAINT providers_audiences_valid CHECK (((cardinality(audiences) > 0) AND (audiences <@ ARRAY['mixed'::text, 'women'::text, 'men'::text, 'kids'::text]))),
    CONSTRAINT providers_single_group_price_positive CHECK (((single_group_price_piastres IS NULL) OR (single_group_price_piastres > 0))),
    CONSTRAINT providers_single_private_price_positive CHECK (((single_private_price_piastres IS NULL) OR (single_private_price_piastres > 0)))
);

ALTER TABLE ONLY public.providers ADD CONSTRAINT providers_pkey PRIMARY KEY (id);

-- After the table it indexes: loading this file runs it top to bottom.
CREATE INDEX providers_approved_kind_idx ON public.providers USING btree (kind) WHERE ((status)::text = 'approved'::text);

CREATE INDEX providers_deletion_requested_idx ON public.providers USING btree (deletion_requested_at) WHERE (deletion_requested_at IS NOT NULL);

-- Quick book link (0137, Node migration): the place's short name, unique, made once by fill_link_slugs().
CREATE UNIQUE INDEX providers_link_slug_idx ON public.providers USING btree (link_slug) WHERE (link_slug IS NOT NULL);

CREATE TABLE public.branches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    name character varying NOT NULL,
    latitude double precision,
    longitude double precision,
    working_hours jsonb,
    gender_policy character varying,
    description text,
    status character varying DEFAULT 'active'::character varying NOT NULL,
    single_group_price_piastres integer CONSTRAINT branches_single_group_price_valid CHECK ((single_group_price_piastres > 0)),
    single_private_price_piastres integer CONSTRAINT branches_single_private_price_valid CHECK ((single_private_price_piastres > 0)),
    session_minutes integer DEFAULT 60 NOT NULL,
    governorate character varying,
    area character varying,
    street character varying(120),
    building character varying(120),
    floor character varying(120),
    landmark character varying(120),
    directions text,
    what_to_bring text,
    pool_features jsonb DEFAULT '[]'::jsonb NOT NULL,
    pool_note text,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.branches ADD CONSTRAINT branches_pkey PRIMARY KEY (id);
CREATE INDEX index_branches_on_provider_id ON public.branches USING btree (provider_id);

CREATE TABLE public.availability_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    coach_id uuid,
    kind character varying NOT NULL,
    weekday integer NOT NULL,
    start_time time without time zone NOT NULL,
    end_time time without time zone NOT NULL,
    capacity integer,
    member_seats integer DEFAULT 0 NOT NULL CONSTRAINT availability_rules_member_seats_check CHECK ((member_seats >= 0)),
    note text,
    published boolean DEFAULT false NOT NULL,
    audience character varying DEFAULT 'mixed' NOT NULL,
    sport_id uuid NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    whole_place boolean DEFAULT false NOT NULL,
    covered boolean DEFAULT false NOT NULL,
    timetable_id uuid,
    kinds text[] NOT NULL,
    audiences text[] NOT NULL,
    at_once integer DEFAULT 1 NOT NULL,
    group_size integer,
    set_id uuid,
    set_place smallint,
    CONSTRAINT availability_rules_at_once_valid CHECK (((at_once >= 1) AND (at_once <= 20))),
    CONSTRAINT availability_rules_audiences_valid CHECK ((((cardinality(audiences) >= 1) AND (cardinality(audiences) <= 4)) AND (audiences <@ ARRAY['mixed'::text, 'women'::text, 'men'::text, 'kids'::text]))),
    CONSTRAINT availability_rules_group_size_valid CHECK (
CASE
    WHEN ('group'::text = ANY (kinds)) THEN ((group_size >= 1) AND (group_size <= 1000))
    ELSE (group_size IS NULL)
END),
    CONSTRAINT availability_rules_kinds_valid CHECK ((((cardinality(kinds) >= 1) AND (cardinality(kinds) <= 2)) AND (kinds <@ ARRAY['private'::text, 'group'::text]))),
    CONSTRAINT availability_rules_member_seats_group_only CHECK (((member_seats = 0) OR (kinds = ARRAY['group'::text]))),
    CONSTRAINT availability_rules_set_place_valid CHECK (((set_place >= 1) AND (set_place <= 20))),
    CONSTRAINT availability_rules_set_together CHECK (((set_id IS NULL) = (set_place IS NULL))),
    CONSTRAINT availability_rules_whole_place_women CHECK (((NOT whole_place) OR (audiences = ARRAY['women'::text])))
);

ALTER TABLE ONLY public.availability_rules ADD CONSTRAINT availability_rules_pkey PRIMARY KEY (id);
CREATE INDEX index_availability_rules_on_provider_id ON public.availability_rules USING btree (provider_id);
CREATE INDEX index_availability_rules_on_branch_id ON public.availability_rules USING btree (branch_id);
CREATE INDEX availability_rules_provider_branch_idx ON public.availability_rules USING btree (provider_id, branch_id);
ALTER TABLE ONLY public.availability_rules ADD CONSTRAINT availability_rules_provider_id_fkey FOREIGN KEY (provider_id) REFERENCES public.providers(id);
ALTER TABLE ONLY public.availability_rules ADD CONSTRAINT availability_rules_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);

CREATE TABLE public.session_slots (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    coach_id uuid,
    rule_id uuid,
    kind character varying,
    starts_at timestamp with time zone NOT NULL,
    ends_at timestamp with time zone NOT NULL,
    capacity integer NOT NULL,
    booked_count integer DEFAULT 0 NOT NULL,
    status character varying DEFAULT 'open'::character varying NOT NULL,
    audience character varying DEFAULT 'mixed'::character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    cancelled_at timestamp with time zone,
    cancel_reason text,
    cancelled_by uuid,
    rescheduled_at timestamp with time zone,
    rescheduled_from timestamp with time zone,
    reschedule_note text,
    rescheduled_by uuid,
    rule_starts_at timestamp with time zone,
    coach_changed_at timestamp with time zone,
    coach_changed_from_name text,
    coach_change_note text,
    coach_changed_by uuid,
    cancelled_by_admin boolean DEFAULT false NOT NULL,
    cancelled_coach_leaving boolean DEFAULT false NOT NULL,
    rescheduled_by_admin boolean DEFAULT false NOT NULL,
    coach_changed_by_admin boolean DEFAULT false NOT NULL,
    sport_id uuid NOT NULL,
    closed_at timestamp with time zone,
    finished_at timestamp with time zone,
    finished_by text,
    finish_reminded_at timestamp with time zone,
    whole_place boolean DEFAULT false NOT NULL,
    covered boolean DEFAULT false NOT NULL,
    needs_coach_reminded smallint DEFAULT 0 NOT NULL,
    decided_at timestamp with time zone DEFAULT now(),
    place smallint DEFAULT 1 NOT NULL,
    CONSTRAINT session_slots_decided_together CHECK ((((kind IS NULL) = (audience IS NULL)) AND ((kind IS NULL) = (decided_at IS NULL)))),
    CONSTRAINT session_slots_needs_coach_reminded_valid CHECK (((needs_coach_reminded >= 0) AND (needs_coach_reminded <= 4))),
    CONSTRAINT session_slots_place_valid CHECK (((place >= 1) AND (place <= 20))),
    CONSTRAINT session_slots_undecided_empty CHECK (((decided_at IS NOT NULL) OR ((capacity = 0) AND (booked_count = 0)))),
    CONSTRAINT session_slots_whole_place_women CHECK (((NOT whole_place) OR ((audience)::text = 'women'::text))),
    CONSTRAINT session_slots_finished_by_valid CHECK ((finished_by = ANY (ARRAY['coach'::text, 'owner'::text, 'auto'::text, 'admin'::text])))
);

ALTER TABLE ONLY public.session_slots ADD CONSTRAINT session_slots_pkey PRIMARY KEY (id);
-- Open sessions nobody finished yet, by end time: the worker's reminder and auto-finish sweeps (Node migration 0121).
CREATE INDEX session_slots_unfinished_end_idx ON public.session_slots USING btree (ends_at) WHERE ((status = 'open'::text) AND (finished_at IS NULL));
CREATE INDEX index_session_slots_on_provider_id ON public.session_slots USING btree (provider_id);
-- An academy coach's chats list: the clients of the sessions they coach (Node migration 0117).
CREATE INDEX session_slots_coach_idx ON public.session_slots USING btree (coach_id) WHERE (coach_id IS NOT NULL);
-- C (Node migration 0134): one weekly time runs several sessions at once, one per place.
CREATE UNIQUE INDEX session_slots_rule_start_place_idx ON public.session_slots USING btree (rule_id, starts_at, place) WHERE (rule_id IS NOT NULL);
-- A4 (Node migration 0133): booked academy sessions that still need a coach, for the owner's list and reminders.
CREATE INDEX session_slots_needs_coach_idx ON public.session_slots USING btree (provider_id, starts_at) WHERE ((coach_id IS NULL) AND (booked_count > 0) AND ((status)::text <> 'cancelled'::text));
CREATE INDEX session_slots_branch_kind_start_idx ON public.session_slots USING btree (provider_id, branch_id, kind, starts_at) WHERE (status <> 'cancelled'::text);
ALTER TABLE ONLY public.session_slots ADD CONSTRAINT session_slots_provider_id_fkey FOREIGN KEY (provider_id) REFERENCES public.providers(id);
ALTER TABLE ONLY public.session_slots ADD CONSTRAINT session_slots_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);

CREATE TABLE public.gym_users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    name character varying NOT NULL,
    phone character varying NOT NULL,
    email character varying,
    password_hash character varying,
    phone_verified_at timestamp(6) without time zone,
    is_owner boolean DEFAULT false NOT NULL,
    status character varying DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    coaches boolean DEFAULT true NOT NULL,
    gender text,
    coaching_since integer,
    languages jsonb DEFAULT '[]'::jsonb NOT NULL,
    approval_status text DEFAULT 'waiting'::text NOT NULL CONSTRAINT gym_users_approval_status_valid CHECK ((approval_status = ANY (ARRAY['waiting'::text, 'approved'::text, 'rejected'::text]))),
    approval_reason text,
    approval_decided_at timestamp with time zone,
    approval_decided_by uuid,
    approval_waiting_since timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    blocked_phone_mark text,
    language text,
    app_access boolean DEFAULT true NOT NULL,
    CONSTRAINT gym_users_owner_app_access CHECK (((is_owner = false) OR app_access)),
    CONSTRAINT gym_users_language_valid CHECK ((language = ANY (ARRAY['ar'::text, 'en'::text]))),
    CONSTRAINT gym_users_gender_valid CHECK ((gender = ANY (ARRAY['male'::text, 'female'::text]))),
    CONSTRAINT gym_users_coaching_since_valid CHECK (((coaching_since >= 1950) AND (coaching_since <= 2200)))
);

ALTER TABLE ONLY public.gym_users ADD CONSTRAINT gym_users_pkey PRIMARY KEY (id);
CREATE UNIQUE INDEX gym_users_phone_unique ON public.gym_users USING btree (phone) WHERE ((status)::text <> 'removed'::text);
CREATE UNIQUE INDEX gym_users_email_unique ON public.gym_users USING btree (email) WHERE email IS NOT NULL;
CREATE INDEX index_gym_users_on_provider_id ON public.gym_users USING btree (provider_id);
-- The academy coaches waiting for review, counted on every admin page (Node migration 0118).
CREATE INDEX gym_users_waiting_idx ON public.gym_users USING btree (approval_waiting_since, id) WHERE (approval_status = 'waiting'::text);

-- Node migration 0052; Rails owns writes
CREATE TABLE public.coach_branches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    gym_user_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

ALTER TABLE ONLY public.coach_branches ADD CONSTRAINT coach_branches_pkey PRIMARY KEY (id);
CREATE UNIQUE INDEX coach_branches_member_branch_idx ON public.coach_branches USING btree (gym_user_id, branch_id);
CREATE INDEX coach_branches_branch_id_idx ON public.coach_branches USING btree (branch_id);
ALTER TABLE ONLY public.coach_branches ADD CONSTRAINT coach_branches_gym_user_id_fkey FOREIGN KEY (gym_user_id) REFERENCES public.gym_users(id);
ALTER TABLE ONLY public.coach_branches ADD CONSTRAINT coach_branches_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES public.branches(id);

CREATE TABLE public.roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    name character varying NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    permissions jsonb DEFAULT '[]'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.roles ADD CONSTRAINT roles_pkey PRIMARY KEY (id);
CREATE INDEX index_roles_on_provider_id ON public.roles USING btree (provider_id);
CREATE UNIQUE INDEX index_roles_on_provider_id_and_name ON public.roles USING btree (provider_id, name);

CREATE TABLE public.user_branch_roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    gym_user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.user_branch_roles ADD CONSTRAINT user_branch_roles_pkey PRIMARY KEY (id);
CREATE INDEX index_user_branch_roles_on_gym_user_id ON public.user_branch_roles USING btree (gym_user_id);
CREATE INDEX index_user_branch_roles_on_role_id ON public.user_branch_roles USING btree (role_id);
CREATE INDEX index_user_branch_roles_on_branch_id ON public.user_branch_roles USING btree (branch_id);
CREATE UNIQUE INDEX index_user_branch_roles_on_gym_user_id_role_id_branch_id ON public.user_branch_roles USING btree (gym_user_id, role_id, branch_id);

CREATE TABLE public.provider_refresh_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    gym_user_id uuid NOT NULL,
    token text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

ALTER TABLE ONLY public.provider_refresh_tokens ADD CONSTRAINT provider_refresh_tokens_pkey PRIMARY KEY (id);
CREATE INDEX index_provider_refresh_tokens_on_gym_user_id ON public.provider_refresh_tokens USING btree (gym_user_id);

CREATE TABLE public.provider_status_changes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    admin_id uuid,
    from_status character varying,
    to_status character varying NOT NULL,
    reason text,
    commission_percent numeric(5,2),
    created_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.provider_status_changes ADD CONSTRAINT provider_status_changes_pkey PRIMARY KEY (id);
CREATE INDEX index_provider_status_changes_on_provider_id ON public.provider_status_changes USING btree (provider_id);

CREATE TABLE public.meal_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    subscription_id uuid,
    log_date date NOT NULL,
    meal_slot text NOT NULL,
    plan_meal_id uuid,
    plan_option_id uuid,
    source text NOT NULL,
    photo_key text,
    note text,
    kcal integer NOT NULL,
    protein_g numeric(7,2) NOT NULL,
    carbs_g numeric(7,2) NOT NULL,
    fat_g numeric(7,2) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    plan_meal_kcal integer,
    day_target_kcal integer,
    photo_keys text[] DEFAULT '{}'::text[] NOT NULL,
    CONSTRAINT meal_logs_photo_keys_max CHECK ((cardinality(photo_keys) <= 4))
);

CREATE TABLE public.meal_log_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    meal_log_id uuid NOT NULL,
    "position" integer NOT NULL,
    name text NOT NULL,
    amount numeric(7,2) NOT NULL,
    unit text NOT NULL,
    grams numeric(7,2) NOT NULL,
    kcal integer,
    protein_g numeric(7,2),
    carbs_g numeric(7,2),
    fat_g numeric(7,2),
    food_id uuid,
    estimated boolean NOT NULL
);

CREATE TABLE public.meal_analyses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    outcome text NOT NULL,
    photo_key text,
    photo_keys text[] DEFAULT '{}'::text[] NOT NULL,
    CONSTRAINT meal_analyses_photo_keys_max CHECK ((cardinality(photo_keys) <= 4))
);

ALTER TABLE ONLY public.meal_logs ADD CONSTRAINT meal_logs_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.meal_log_items ADD CONSTRAINT meal_log_items_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.meal_analyses ADD CONSTRAINT meal_analyses_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.meal_logs ADD CONSTRAINT meal_logs_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.meal_log_items ADD CONSTRAINT meal_log_items_meal_log_id_meal_logs_id_fk FOREIGN KEY (meal_log_id) REFERENCES public.meal_logs(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.meal_log_items ADD CONSTRAINT meal_log_items_food_id_foods_id_fk FOREIGN KEY (food_id) REFERENCES public.foods(id);
ALTER TABLE ONLY public.meal_analyses ADD CONSTRAINT meal_analyses_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
CREATE INDEX meal_logs_client_day_idx ON public.meal_logs USING btree (client_id, log_date);
CREATE UNIQUE INDEX meal_logs_client_day_slot_uniq ON public.meal_logs USING btree (client_id, log_date, meal_slot) WHERE (meal_slot = ANY (ARRAY['breakfast'::text, 'lunch'::text, 'dinner'::text]));
CREATE INDEX meal_log_items_log_idx ON public.meal_log_items USING btree (meal_log_id);
CREATE INDEX meal_analyses_client_time_idx ON public.meal_analyses USING btree (client_id, created_at);

CREATE TABLE public.provider_packages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    name character varying NOT NULL,
    duration_days integer NOT NULL,
    price_piastres integer NOT NULL,
    archived_at timestamp with time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    session_count integer,
    booking_type character varying,
    party_size integer,
    sport_id uuid NOT NULL,
    branch_id uuid
);

CREATE TABLE public.provider_age_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    sport_id uuid,
    min_age integer NOT NULL,
    max_age integer NOT NULL,
    private_ok boolean NOT NULL,
    group_ok boolean NOT NULL,
    with_adults_ok boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT provider_age_rules_ages_check CHECK (((min_age >= 1) AND (max_age <= 17) AND (min_age <= max_age))),
    CONSTRAINT provider_age_rules_kind_check CHECK ((private_ok OR group_ok))
);

CREATE TABLE public.documents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_id uuid NOT NULL,
    kind character varying NOT NULL,
    name character varying,
    issuer character varying,
    file_path text NOT NULL,
    original_filename character varying,
    content_type character varying,
    byte_size integer,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    rejection_reason text,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.provider_packages ADD CONSTRAINT provider_packages_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.documents ADD CONSTRAINT documents_pkey PRIMARY KEY (id);
CREATE INDEX index_provider_packages_on_provider_id ON public.provider_packages USING btree (provider_id);
CREATE INDEX index_documents_on_provider_id ON public.documents USING btree (provider_id);
ALTER TABLE ONLY public.documents ADD CONSTRAINT documents_provider_id_fkey FOREIGN KEY (provider_id) REFERENCES public.providers(id);

--
-- Node-owned (CoachNa_api drizzle/0043_support_tickets.sql, widened by 0044_ticket_statuses.sql): support tickets opened by a patient
-- or a coach, answered by admins. Hand-copied here (this repo has no migrations).
--

CREATE TABLE public.support_tickets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    opener_type text NOT NULL,
    opener_id uuid NOT NULL,
    topic text NOT NULL,
    subject text NOT NULL,
    status text DEFAULT 'open'::text NOT NULL,
    subscription_id uuid,
    payment_id uuid,
    opener_last_read_at timestamp with time zone,
    last_activity_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    closed_at timestamp with time zone,
    resolved_at timestamp with time zone,
    CONSTRAINT support_tickets_opener_type_check CHECK ((opener_type = ANY (ARRAY['client'::text, 'coach'::text]))),
    CONSTRAINT support_tickets_topic_check CHECK ((topic = ANY (ARRAY['payment'::text, 'subscription'::text, 'coach_or_client'::text, 'app'::text, 'other'::text]))),
    CONSTRAINT support_tickets_subject_length CHECK (((char_length(subject) >= 3) AND (char_length(subject) <= 120))),
    CONSTRAINT support_tickets_status_check CHECK ((status = ANY (ARRAY['open'::text, 'in_progress'::text, 'answered'::text, 'resolved'::text, 'closed'::text])))
);

CREATE TABLE public.support_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    ticket_id uuid NOT NULL,
    author_type text NOT NULL,
    author_id uuid NOT NULL,
    body text,
    photo_keys text[] DEFAULT '{}'::text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_messages_author_type_check CHECK ((author_type = ANY (ARRAY['client'::text, 'coach'::text, 'admin'::text]))),
    CONSTRAINT support_messages_body_length CHECK (((body IS NULL) OR ((char_length(body) >= 1) AND (char_length(body) <= 4000)))),
    CONSTRAINT support_messages_photo_keys_max CHECK ((cardinality(photo_keys) <= 3)),
    CONSTRAINT support_messages_body_or_photo CHECK (((body IS NOT NULL) OR (cardinality(photo_keys) > 0)))
);

ALTER TABLE ONLY public.support_tickets ADD CONSTRAINT support_tickets_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.support_messages ADD CONSTRAINT support_messages_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.support_tickets ADD CONSTRAINT support_tickets_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE SET NULL;
ALTER TABLE ONLY public.support_tickets ADD CONSTRAINT support_tickets_payment_id_payments_id_fk FOREIGN KEY (payment_id) REFERENCES public.payments(id) ON DELETE SET NULL;
ALTER TABLE ONLY public.support_messages ADD CONSTRAINT support_messages_ticket_id_support_tickets_id_fk FOREIGN KEY (ticket_id) REFERENCES public.support_tickets(id) ON DELETE CASCADE;
CREATE INDEX support_tickets_opener_activity_idx ON public.support_tickets USING btree (opener_type, opener_id, last_activity_at DESC);
CREATE INDEX support_tickets_status_activity_idx ON public.support_tickets USING btree (status, last_activity_at);
CREATE INDEX support_messages_ticket_created_idx ON public.support_messages USING btree (ticket_id, created_at);

-- Client reviews of providers (Node-owned; Rails reads them for GET /provider/reviews).
-- gym_reviews: Node migration 0032. training_reviews: Node migration 0036 (trainers/academies).
CREATE TABLE public.gym_reviews (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subscription_id uuid,
    client_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    rating integer NOT NULL,
    body text,
    status text DEFAULT 'visible'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT gym_reviews_body_length CHECK (((body IS NULL) OR ((char_length(body) >= 1) AND (char_length(body) <= 1000)))),
    CONSTRAINT gym_reviews_rating_range CHECK (((rating >= 1) AND (rating <= 5))),
    CONSTRAINT gym_reviews_status_valid CHECK ((status = ANY (ARRAY['visible'::text, 'hidden'::text])))
);

CREATE TABLE public.training_reviews (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    booking_id uuid,
    rating integer NOT NULL,
    body text,
    status text DEFAULT 'visible'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    coach_id uuid,
    tags jsonb DEFAULT '[]'::jsonb NOT NULL,
    CONSTRAINT training_reviews_body_length CHECK (((body IS NULL) OR ((char_length(body) >= 1) AND (char_length(body) <= 1000)))),
    CONSTRAINT training_reviews_rating_range CHECK (((rating >= 1) AND (rating <= 5))),
    CONSTRAINT training_reviews_status_valid CHECK ((status = ANY (ARRAY['visible'::text, 'hidden'::text])))
);

-- branch_reviews: Node migration 0098 (a client's stars for an academy branch).
CREATE TABLE public.branch_reviews (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    booking_id uuid,
    rating integer NOT NULL,
    status text DEFAULT 'visible'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT branch_reviews_rating_range CHECK (((rating >= 1) AND (rating <= 5))),
    CONSTRAINT branch_reviews_status_valid CHECK ((status = ANY (ARRAY['visible'::text, 'hidden'::text])))
);

ALTER TABLE ONLY public.branch_reviews ADD CONSTRAINT branch_reviews_pkey PRIMARY KEY (id);
CREATE UNIQUE INDEX branch_reviews_client_branch_unique ON public.branch_reviews USING btree (client_id, branch_id) WHERE (status <> 'hidden'::text);
CREATE INDEX branch_reviews_provider_status_idx ON public.branch_reviews USING btree (provider_id, status);
CREATE INDEX branch_reviews_branch_status_idx ON public.branch_reviews USING btree (branch_id, status);
ALTER TABLE ONLY public.branch_reviews ADD CONSTRAINT branch_reviews_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.gym_reviews ADD CONSTRAINT gym_reviews_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.training_reviews ADD CONSTRAINT training_reviews_pkey PRIMARY KEY (id);
CREATE INDEX gym_reviews_provider_status_idx ON public.gym_reviews USING btree (provider_id, status);
CREATE UNIQUE INDEX gym_reviews_subscription_unique ON public.gym_reviews USING btree (subscription_id) WHERE ((subscription_id IS NOT NULL) AND (status <> 'hidden'::text));
CREATE UNIQUE INDEX training_reviews_client_coach_unique ON public.training_reviews USING btree (client_id, provider_id, COALESCE(coach_id, '00000000-0000-0000-0000-000000000000'::uuid)) WHERE (status <> 'hidden'::text);
CREATE INDEX training_reviews_coach_idx ON public.training_reviews USING btree (coach_id) WHERE (coach_id IS NOT NULL);
CREATE INDEX training_reviews_provider_status_idx ON public.training_reviews USING btree (provider_id, status);
ALTER TABLE ONLY public.gym_reviews ADD CONSTRAINT gym_reviews_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id);
ALTER TABLE ONLY public.gym_reviews ADD CONSTRAINT gym_reviews_subscription_id_subscriptions_id_fk FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE SET NULL;
ALTER TABLE ONLY public.training_reviews ADD CONSTRAINT training_reviews_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id);

-- Client session bookings (Node-owned, migration 0046; Rails reads it for GET /provider/sessions).
-- The subscription_id FK to subscriptions is omitted here so Rails tests needn't build subscriptions.
CREATE TABLE public.bookings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    slot_id uuid NOT NULL,
    subscription_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    party_size integer DEFAULT 1 NOT NULL,
    status text DEFAULT 'booked'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    attendance text,
    attendance_marked_at timestamp with time zone,
    hold_expires_at timestamp with time zone,
    coming text,
    coming_answered_at timestamp with time zone,
    confirm_reminded_at timestamp with time zone,
    rate_asked_at timestamp with time zone,
    confirm_first_reminded_at timestamp with time zone,
    confirm_day_reminded_at timestamp with time zone,
    child_id uuid,
    attendance_marked_by_admin boolean DEFAULT false NOT NULL,
    cancelled_by text,
    cancelled_at timestamp with time zone,
    left_session jsonb,
    switched_from uuid,
    late_switched boolean DEFAULT false NOT NULL,
    cancel_free_hours integer DEFAULT 24 NOT NULL,
    late_switch boolean DEFAULT true NOT NULL,
    late_cancel_returns boolean DEFAULT false NOT NULL,
    cancelled_starts_at timestamp with time zone,
    cancelled_ends_at timestamp with time zone,
    cancelled_early boolean,
    seat_kind character varying,
    seat_audience character varying,
    CONSTRAINT bookings_attendance_valid CHECK (((attendance IS NULL) OR (attendance = ANY (ARRAY['attended'::text, 'missed'::text])))),
    CONSTRAINT bookings_cancelled_by_valid CHECK (((cancelled_by IS NULL) OR (cancelled_by = ANY (ARRAY['client'::text, 'staff'::text]))))
);

ALTER TABLE ONLY public.bookings ADD CONSTRAINT bookings_pkey PRIMARY KEY (id);
CREATE UNIQUE INDEX bookings_client_slot_booked_idx ON public.bookings USING btree (client_id, COALESCE(child_id, '00000000-0000-0000-0000-000000000000'::uuid), slot_id) WHERE (status = ANY (ARRAY['booked'::text, 'pending_payment'::text]));
CREATE UNIQUE INDEX bookings_switched_from_idx ON public.bookings USING btree (switched_from) WHERE (switched_from IS NOT NULL);
CREATE INDEX bookings_hold_idx ON public.bookings USING btree (hold_expires_at) WHERE (hold_expires_at IS NOT NULL);
CREATE INDEX bookings_provider_idx ON public.bookings USING btree (provider_id);
CREATE INDEX bookings_client_idx ON public.bookings USING btree (client_id);
CREATE INDEX bookings_child_idx ON public.bookings USING btree (child_id) WHERE (child_id IS NOT NULL);
CREATE INDEX bookings_slot_idx ON public.bookings USING btree (slot_id);
CREATE INDEX bookings_subscription_idx ON public.bookings USING btree (subscription_id);
ALTER TABLE ONLY public.bookings ADD CONSTRAINT bookings_child_id_client_children_id_fk FOREIGN KEY (child_id) REFERENCES public.client_children(id);
ALTER TABLE ONLY public.bookings ADD CONSTRAINT bookings_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;

-- Photos of a trainer's or academy's place (created by Node migration 0080). Rails writes them.
CREATE TABLE public.provider_photos (
    id uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
    provider_id uuid NOT NULL,
    image_key text NOT NULL,
    image_mime text NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    branch_id uuid,
    CONSTRAINT provider_photos_image_mime_valid CHECK ((image_mime = ANY (ARRAY['image/jpeg'::text, 'image/png'::text, 'image/webp'::text])))
);
CREATE INDEX provider_photos_provider_idx ON public.provider_photos USING btree (provider_id, "position");
CREATE INDEX provider_photos_branch_idx ON public.provider_photos USING btree (branch_id, "position");

-- Node-owned (0116, CoachNa_api drizzle/0116_sports_table.sql): the sports. The admin panel writes them; seeded ids are
-- md5('coachna-sport:' || key)::uuid. `key` never changes and is what the apps send; `shown` = false hides a sport from
-- clients only. Every table stores the sport's id; NULL on a weekly time, session, package or subscription = not known.
CREATE TABLE public.sports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
  key text NOT NULL,
  name_en text NOT NULL,
  name_ar text NOT NULL,
  icon text NOT NULL DEFAULT 'award',
  position integer NOT NULL,
  shown boolean NOT NULL DEFAULT true,
  photo_key text,
  photo_mime text,
  updated_by_admin_id uuid REFERENCES public.admins(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT sports_key_unique UNIQUE (key),
  CONSTRAINT sports_key_valid CHECK (key ~ '^[a-z][a-z0-9_]{1,39}$'),
  CONSTRAINT sports_names CHECK (char_length(name_en) BETWEEN 1 AND 40 AND char_length(name_ar) BETWEEN 1 AND 40)
);
INSERT INTO public.sports (id, key, name_en, name_ar, icon, position)
SELECT md5('coachna-sport:' || k)::uuid, k, en, ar, icon, pos FROM (VALUES
  ('swimming', 'Swimming', 'السباحة', 'waves', 1),
  ('football', 'Football', 'كرة القدم', 'goal', 2),
  ('padel', 'Padel', 'البادل', 'medal', 3),
  ('tennis', 'Tennis', 'التنس', 'circle-dot', 4),
  ('fitness', 'Fitness & strength', 'اللياقة والقوة', 'dumbbell', 5),
  ('basketball', 'Basketball', 'كرة السلة', 'trophy', 6),
  ('volleyball', 'Volleyball', 'الكرة الطائرة', 'volleyball', 7),
  ('martial_arts', 'Martial arts', 'الفنون القتالية', 'hand-fist', 8),
  ('gymnastics', 'Gymnastics', 'الجمباز', 'person-standing', 9),
  ('athletics', 'Athletics', 'ألعاب القوى', 'footprints', 10),
  ('yoga', 'Yoga', 'اليوجا', 'flower', 11)
) v(k, en, ar, icon, pos);
-- An academy's own sports, or a private coach's one sport.
CREATE TABLE public.provider_sports (
  provider_id uuid NOT NULL REFERENCES public.providers(id) ON DELETE CASCADE,
  sport_id uuid NOT NULL REFERENCES public.sports(id),
  created_at timestamptz NOT NULL DEFAULT now(),
    documents_approved boolean DEFAULT false NOT NULL,
  PRIMARY KEY (provider_id, sport_id)
);
CREATE INDEX provider_sports_sport_idx ON public.provider_sports (sport_id);
-- An academy coach's own sports (also the owner's, when the owner coaches).
CREATE TABLE public.coach_sports (
  gym_user_id uuid NOT NULL REFERENCES public.gym_users(id) ON DELETE CASCADE,
  sport_id uuid NOT NULL REFERENCES public.sports(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (gym_user_id, sport_id)
);
CREATE INDEX coach_sports_sport_idx ON public.coach_sports (sport_id);
-- The sport of a weekly time, session, package and subscription. Each index also finds who uses a sport.
ALTER TABLE ONLY public.availability_rules ADD CONSTRAINT availability_rules_sport_id_fkey FOREIGN KEY (sport_id) REFERENCES public.sports(id);
ALTER TABLE ONLY public.session_slots ADD CONSTRAINT session_slots_sport_id_fkey FOREIGN KEY (sport_id) REFERENCES public.sports(id);
ALTER TABLE ONLY public.provider_packages ADD CONSTRAINT provider_packages_sport_id_fkey FOREIGN KEY (sport_id) REFERENCES public.sports(id);
ALTER TABLE ONLY public.provider_packages ADD CONSTRAINT provider_packages_branch_id_fk FOREIGN KEY (branch_id) REFERENCES public.branches(id);
ALTER TABLE ONLY public.subscriptions ADD CONSTRAINT subscriptions_sport_id_fkey FOREIGN KEY (sport_id) REFERENCES public.sports(id);
CREATE INDEX availability_rules_sport_idx ON public.availability_rules (sport_id);
CREATE INDEX session_slots_sport_idx ON public.session_slots (sport_id);
CREATE INDEX provider_packages_sport_idx ON public.provider_packages (sport_id);
CREATE INDEX subscriptions_sport_idx ON public.subscriptions (sport_id);

-- Sport documents, and who takes clients (Node migration 0111; by sport id since 0116).
-- The documents CoachNa requires for each sport: admin's own list, in place of the two fixed swimming cards (0102).
-- Written by Rails. Who sends one: the academy itself, each of its coaches, a private coach, or any mix.
CREATE TABLE public.sport_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
  sport_id uuid NOT NULL REFERENCES public.sports(id),
  name_en text NOT NULL,
  name_ar text NOT NULL,
  from_academy boolean NOT NULL DEFAULT false,
  from_academy_coach boolean NOT NULL DEFAULT false,
  from_private_coach boolean NOT NULL DEFAULT false,
  show_to_clients boolean NOT NULL DEFAULT false,
  archived_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT sport_documents_sender CHECK (from_academy OR from_academy_coach OR from_private_coach),
  CONSTRAINT sport_documents_names CHECK (char_length(name_en) BETWEEN 1 AND 60 AND char_length(name_ar) BETWEEN 1 AND 60)
);
-- No two documents of a sport share a name, whatever the case. A removed one gives its name back. They also find a sport's documents.
CREATE UNIQUE INDEX sport_documents_name_en_unique ON public.sport_documents (sport_id, lower(name_en)) WHERE archived_at IS NULL;
CREATE UNIQUE INDEX sport_documents_name_ar_unique ON public.sport_documents (sport_id, lower(name_ar)) WHERE archived_at IS NULL;
-- The files sent for them. No gym_user_id: the academy's or private coach's own. Served only through the servers, which
-- check each time who asks. A new file waits beside the approved one, which counts until then.
CREATE TABLE public.sport_document_files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
  sport_document_id uuid NOT NULL REFERENCES public.sport_documents(id),
  provider_id uuid NOT NULL REFERENCES public.providers(id) ON DELETE CASCADE,
  gym_user_id uuid REFERENCES public.gym_users(id) ON DELETE CASCADE,
  file_key text NOT NULL,
  file_mime text NOT NULL,
  original_filename text,
  byte_size integer,
  status text NOT NULL DEFAULT 'waiting',
  rejection_reason text,
  decided_at timestamptz,
  decided_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT sport_document_files_status_valid CHECK (status IN ('waiting', 'approved', 'rejected'))
);
CREATE UNIQUE INDEX sport_document_files_one_approved ON public.sport_document_files (provider_id, gym_user_id, sport_document_id) NULLS NOT DISTINCT WHERE status = 'approved';
-- Also finds the files waiting for CoachNa.
CREATE UNIQUE INDEX sport_document_files_one_open ON public.sport_document_files (provider_id, gym_user_id, sport_document_id) NULLS NOT DISTINCT WHERE status <> 'approved';
CREATE INDEX sport_document_files_provider_idx ON public.sport_document_files (provider_id);
CREATE INDEX sport_document_files_coach_idx ON public.sport_document_files (gym_user_id);
CREATE INDEX sport_document_files_document_idx ON public.sport_document_files (sport_document_id);
-- The files waiting for review, for the same count (Node migration 0118).
CREATE INDEX sport_document_files_waiting_idx ON public.sport_document_files (gym_user_id) WHERE status = 'waiting';
-- Query shape: same as 0111, the coach's own list read from coach_sports, no fallback to the academy's list (D2).
-- Approved 2026-12-21.
-- Whether clients may see and book this coach for this sport: the one place that says so, asked by Node and Rails.
-- Always for a private coach or gym. At an academy: an approved member who coaches (no coach = the owner), with no
-- required document of the sport missing an approved file. A time without a sport counts as every sport its coach
-- teaches (that coach's coach_sports). Node migration 0116.
CREATE FUNCTION public.academy_set_approved(of_provider uuid, of_sport uuid) RETURNS boolean
    LANGUAGE sql STABLE
    AS $$
  SELECT EXISTS (
    SELECT 1 FROM providers p
    WHERE p.id = of_provider AND p.kind = 'academy'
      AND EXISTS (SELECT 1 FROM sport_documents d WHERE d.sport_id = of_sport AND d.archived_at IS NULL AND d.from_academy_coach)
      -- hidden: a sport the academy offers (by its key, provider_sports_pkey)
      AND (p.show_coaches OR EXISTS (SELECT 1 FROM provider_sports ps WHERE ps.provider_id = of_provider AND ps.sport_id = of_sport))
      AND EXISTS (
        SELECT 1 FROM gym_users h
        WHERE h.provider_id = p.id AND h.status <> 'removed' AND h.approval_status <> 'rejected'
          AND CASE WHEN p.show_coaches
                   THEN h.coaches AND EXISTS (SELECT 1 FROM coach_sports cs WHERE cs.gym_user_id = h.id AND cs.sport_id = of_sport)
                   ELSE h.is_owner END
          AND NOT EXISTS (
            SELECT 1 FROM sport_documents d
            WHERE d.sport_id = of_sport AND d.archived_at IS NULL AND d.from_academy_coach
              AND NOT EXISTS (SELECT 1 FROM sport_document_files f
                              WHERE f.provider_id = p.id AND f.gym_user_id = h.id AND f.sport_document_id = d.id AND f.status = 'approved'))))
$$;

CREATE FUNCTION public.academy_set_holder(of_provider uuid, of_sport uuid) RETURNS uuid
    LANGUAGE plpgsql STABLE
    AS $$
BEGIN
  RETURN (
    SELECT h.id FROM gym_users h JOIN providers p ON p.id = h.provider_id
    WHERE h.provider_id = of_provider AND p.kind = 'academy' AND h.status <> 'removed' AND h.approval_status <> 'rejected'
      AND CASE WHEN p.show_coaches
               THEN h.coaches AND EXISTS (SELECT 1 FROM coach_sports cs WHERE cs.gym_user_id = h.id AND cs.sport_id = of_sport OFFSET 0)
               ELSE h.is_owner END
      AND (p.show_coaches OR EXISTS (SELECT 1 FROM provider_sports ps WHERE ps.provider_id = of_provider AND ps.sport_id = of_sport))
      AND EXISTS (SELECT 1 FROM sport_documents d WHERE d.sport_id = of_sport AND d.archived_at IS NULL AND d.from_academy_coach)
      AND NOT EXISTS (
        SELECT 1 FROM sport_documents d
        WHERE d.sport_id = of_sport AND d.archived_at IS NULL AND d.from_academy_coach
          AND NOT EXISTS (SELECT 1 FROM sport_document_files f WHERE f.provider_id = h.provider_id AND f.gym_user_id = h.id
                            AND f.sport_document_id = d.id AND f.status <> 'rejected' OFFSET 0))
    ORDER BY h.is_owner DESC, h.created_at, h.id LIMIT 1);
END
$$;

CREATE FUNCTION public.refresh_documents_approved(of_provider uuid, of_sports uuid[] DEFAULT NULL::uuid[]) RETURNS uuid[]
    LANGUAGE plpgsql
    AS $$
DECLARE
  opened uuid[];
BEGIN
  PERFORM 1 FROM provider_sports ps
  WHERE ps.provider_id = of_provider AND (of_sports IS NULL OR ps.sport_id = ANY (of_sports))
  ORDER BY ps.sport_id
  FOR NO KEY UPDATE;

  WITH changed AS (
    UPDATE provider_sports ps SET documents_approved = x.ok
    FROM (SELECT ps2.sport_id, academy_set_approved(ps2.provider_id, ps2.sport_id) AS ok
          FROM provider_sports ps2
          WHERE ps2.provider_id = of_provider AND (of_sports IS NULL OR ps2.sport_id = ANY (of_sports))
            AND EXISTS (SELECT 1 FROM providers p WHERE p.id = of_provider AND p.kind = 'academy')) x
    WHERE ps.provider_id = of_provider AND ps.sport_id = x.sport_id AND ps.documents_approved IS DISTINCT FROM x.ok
    RETURNING ps.sport_id, x.ok
  )
  SELECT coalesce(array_agg(sport_id ORDER BY sport_id) FILTER (WHERE ok), '{}') INTO opened FROM changed;
  RETURN opened;
END
$$;

CREATE FUNCTION public.refresh_documents_approved_of_sport(of_sport uuid) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
  changed integer;
BEGIN
  -- Driven from provider_sports by sport (provider_sports_sport_idx); each place looked up by id (providers_pkey), never read whole.
  PERFORM 1 FROM provider_sports ps
  CROSS JOIN LATERAL (SELECT 1 FROM providers p WHERE p.id = ps.provider_id AND p.kind = 'academy' OFFSET 0) a
  WHERE ps.sport_id = of_sport
  ORDER BY ps.provider_id
  FOR NO KEY UPDATE OF ps;

  UPDATE provider_sports ps SET documents_approved = x.ok
  FROM (SELECT ps2.provider_id, academy_set_approved(ps2.provider_id, ps2.sport_id) AS ok
        FROM provider_sports ps2
        CROSS JOIN LATERAL (SELECT 1 FROM providers p WHERE p.id = ps2.provider_id AND p.kind = 'academy' OFFSET 0) a
        WHERE ps2.sport_id = of_sport) x
  WHERE ps.sport_id = of_sport AND ps.provider_id = x.provider_id AND ps.documents_approved IS DISTINCT FROM x.ok;
  GET DIAGNOSTICS changed = ROW_COUNT;
  RETURN changed;
END
$$;

-- Quick book link (0137): gives every academy and private coach without a short name one (see the Node migration).
CREATE FUNCTION public.fill_link_slugs() RETURNS integer
    LANGUAGE sql
    AS $$
  WITH base AS (
    SELECT id, created_at, left(trim(both '-' from regexp_replace(lower(name), '[^a-z0-9]+', '-', 'g')), 50) AS s
    FROM providers
    WHERE kind IN ('academy', 'trainer') AND link_slug IS NULL
  ), clean AS (
    SELECT id, created_at,
           CASE WHEN length(s) >= 3 THEN trim(both '-' from s) ELSE 'place-' || left(replace(id::text, '-', ''), 8) END AS s
    FROM base
  ), numbered AS (
    SELECT id, s, CASE WHEN n = 1 THEN s ELSE s || '-' || n END AS c
    FROM (SELECT id, s, row_number() OVER (PARTITION BY s ORDER BY created_at, id) AS n FROM clean) x
  ), ranked AS (
    SELECT id, s, c,
           row_number() OVER (PARTITION BY c ORDER BY (c = s) DESC, id) AS k,
           EXISTS (SELECT 1 FROM providers p WHERE p.link_slug = numbered.c) AS taken
    FROM numbered
  ), done AS (
    UPDATE providers p
    SET link_slug = CASE WHEN r.k = 1 AND NOT r.taken THEN r.c ELSE r.s || '-' || left(replace(r.id::text, '-', ''), 8) END
    FROM ranked r
    WHERE p.id = r.id
    RETURNING 1
  )
  SELECT count(*)::integer FROM done
$$;

-- Quick book link M2 (0142): gives one new academy or private coach its short name, by id (see the Node migration).
CREATE FUNCTION public.fill_link_slug(p_id uuid) RETURNS text
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_name text;
  v_kind text;
  v_slug text;
  v_base text;
  v_tail text := left(replace(p_id::text, '-', ''), 8);
BEGIN
  SELECT name, kind, link_slug INTO v_name, v_kind, v_slug FROM providers WHERE id = p_id;
  IF NOT FOUND OR v_slug IS NOT NULL OR v_kind NOT IN ('academy', 'trainer') THEN
    RETURN v_slug;
  END IF;

  v_base := left(trim(both '-' from regexp_replace(lower(v_name), '[^a-z0-9]+', '-', 'g')), 50);
  v_base := CASE WHEN length(v_base) >= 3 THEN trim(both '-' from v_base) ELSE 'place-' || v_tail END;
  v_slug := CASE WHEN EXISTS (SELECT 1 FROM providers WHERE link_slug = v_base) THEN v_base || '-' || v_tail ELSE v_base END;
  BEGIN
    UPDATE providers SET link_slug = v_slug WHERE id = p_id;
  EXCEPTION WHEN unique_violation THEN
    -- Another new place took the same name between the check and the save.
    v_slug := v_base || '-' || v_tail;
    UPDATE providers SET link_slug = v_slug WHERE id = p_id;
  END;
  RETURN v_slug;
END
$$;

CREATE FUNCTION public.refresh_all_documents_approved() RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
  changed integer;
BEGIN
  PERFORM 1 FROM provider_sports ps
  WHERE EXISTS (SELECT 1 FROM providers p WHERE p.id = ps.provider_id AND p.kind = 'academy')
  ORDER BY ps.provider_id, ps.sport_id
  FOR NO KEY UPDATE OF ps;

  UPDATE provider_sports ps SET documents_approved = x.ok
  FROM (SELECT ps2.provider_id, ps2.sport_id, academy_set_approved(ps2.provider_id, ps2.sport_id) AS ok
        FROM provider_sports ps2 JOIN providers p ON p.id = ps2.provider_id AND p.kind = 'academy') x
  WHERE ps.provider_id = x.provider_id AND ps.sport_id = x.sport_id AND ps.documents_approved IS DISTINCT FROM x.ok;
  GET DIAGNOSTICS changed = ROW_COUNT;
  RETURN changed;
END
$$;

CREATE FUNCTION public.coach_takes_clients(of_provider uuid, of_coach uuid, of_sport uuid) RETURNS boolean
    LANGUAGE sql STABLE
    AS $$
  SELECT p.kind <> 'academy' OR (
    (of_coach IS NULL OR EXISTS (
      SELECT 1 FROM gym_users m
      WHERE m.provider_id = p.id AND m.id = of_coach
        AND m.status <> 'removed' AND m.coaches AND m.approval_status <> 'rejected'
    ))
    AND (
      NOT EXISTS (SELECT 1 FROM sport_documents d
                  WHERE d.sport_id = of_sport AND d.archived_at IS NULL AND d.from_academy_coach)
      OR EXISTS (SELECT 1 FROM provider_sports ps
                 WHERE ps.provider_id = p.id AND ps.sport_id = of_sport AND ps.documents_approved)
    )
  )
  FROM providers p WHERE p.id = of_provider
$$;



-- Node-owned (coaches_api drizzle/0134_open_times.sql): keeps kind/audience and kinds/audiences in step.
CREATE FUNCTION public.availability_rules_mirror() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.kinds IS NULL THEN NEW.kinds := ARRAY[NEW.kind::text];
    ELSE NEW.kind := CASE WHEN 'group' = ANY (NEW.kinds) THEN 'group' ELSE NEW.kinds[1] END; END IF;
    IF NEW.audiences IS NULL THEN NEW.audiences := ARRAY[NEW.audience::text];
    ELSE NEW.audience := CASE WHEN 'mixed' = ANY (NEW.audiences) THEN 'mixed' ELSE NEW.audiences[1] END; END IF;
    IF NOT ('group' = ANY (NEW.kinds)) THEN NEW.group_size := NULL;
    ELSIF NEW.group_size IS NULL THEN NEW.group_size := GREATEST(COALESCE(NEW.capacity, 0) + NEW.member_seats, 1);
    ELSE NEW.capacity := NEW.group_size - NEW.member_seats; END IF;
    RETURN NEW;
  END IF;
  IF NEW.kinds IS DISTINCT FROM OLD.kinds THEN
    NEW.kind := CASE WHEN 'group' = ANY (NEW.kinds) THEN 'group' ELSE NEW.kinds[1] END;
  ELSIF NEW.kind IS DISTINCT FROM OLD.kind THEN NEW.kinds := ARRAY[NEW.kind::text]; END IF;
  IF NEW.audiences IS DISTINCT FROM OLD.audiences THEN
    NEW.audience := CASE WHEN 'mixed' = ANY (NEW.audiences) THEN 'mixed' ELSE NEW.audiences[1] END;
  ELSIF NEW.audience IS DISTINCT FROM OLD.audience THEN NEW.audiences := ARRAY[NEW.audience::text]; END IF;
  IF NOT ('group' = ANY (NEW.kinds)) THEN NEW.group_size := NULL;
  ELSIF NEW.group_size IS DISTINCT FROM OLD.group_size AND NEW.group_size IS NOT NULL THEN
    NEW.capacity := NEW.group_size - NEW.member_seats;
  ELSE
    -- group_size not written: the old columns say it (a writer of kind/capacity/member_seats may change members alone).
    NEW.group_size := GREATEST(COALESCE(NEW.capacity, 0) + NEW.member_seats, 1);
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER availability_rules_mirror BEFORE INSERT OR UPDATE ON public.availability_rules FOR EACH ROW EXECUTE FUNCTION public.availability_rules_mirror();-- Node-owned (CoachNa_api drizzle/0061_home_banners.sql): the photo carousel on the client app's Home.
-- The admin panel writes it (Admin::HomeBannersController); the Node API serves the live ones.
CREATE TABLE public.home_banners (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    image_key text NOT NULL,
    image_mime text NOT NULL,
    title_en text NOT NULL,
    title_ar text NOT NULL,
    tag_en text,
    tag_ar text,
    cta_en text NOT NULL,
    cta_ar text NOT NULL,
    target text NOT NULL,
    target_id uuid,
    "position" integer DEFAULT 0 NOT NULL,
    active boolean DEFAULT true NOT NULL,
    starts_at timestamp with time zone,
    ends_at timestamp with time zone,
    created_by_admin_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    audience text DEFAULT 'client'::text NOT NULL,
    CONSTRAINT home_banners_image_mime_valid CHECK ((image_mime = ANY (ARRAY['image/jpeg'::text, 'image/png'::text, 'image/webp'::text]))),
    CONSTRAINT home_banners_target_valid CHECK ((target = ANY (ARRAY['nutrition_coaches'::text, 'private_coaches'::text, 'academies'::text, 'gyms'::text, 'kids_training'::text, 'coach'::text, 'provider'::text, 'coach_packages'::text, 'coach_single_prices'::text, 'coach_branches'::text, 'coach_schedule'::text, 'coach_chats'::text, 'coach_reviews'::text, 'coach_none'::text]))),
    CONSTRAINT home_banners_target_id_matches CHECK (((target = ANY (ARRAY['coach'::text, 'provider'::text])) = (target_id IS NOT NULL))),
    CONSTRAINT home_banners_tag_pair CHECK (((tag_en IS NULL) = (tag_ar IS NULL))),
    CONSTRAINT home_banners_dates_valid CHECK (((starts_at IS NULL) OR (ends_at IS NULL) OR (ends_at > starts_at))),
    CONSTRAINT home_banners_audience_valid CHECK ((audience = ANY (ARRAY['client'::text, 'coach'::text]))),
    CONSTRAINT home_banners_target_matches_audience CHECK (((audience = 'coach'::text) = (target ~~ 'coach\_%'::text)))
);

ALTER TABLE ONLY public.home_banners ADD CONSTRAINT home_banners_pkey PRIMARY KEY (id);
CREATE INDEX home_banners_active_position_idx ON public.home_banners USING btree (active, "position");
ALTER TABLE ONLY public.home_banners ADD CONSTRAINT home_banners_created_by_admin_id_admins_id_fk FOREIGN KEY (created_by_admin_id) REFERENCES public.admins(id) ON DELETE SET NULL;

-- Node-owned (CoachNa_api drizzle/0107_app_features.sql): what the admin shows in the apps, one row per feature.
-- The admin panel writes it (Admin::FeaturesController); both servers read it.
CREATE TABLE public.app_features (
    key text NOT NULL,
    enabled boolean DEFAULT false NOT NULL,
    updated_by_admin_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT app_features_key_valid CHECK ((key = ANY (ARRAY['academies'::text, 'private_coaches'::text, 'gyms'::text, 'nutrition'::text, 'meal_calcs'::text, 'healthy_food'::text])))
);

ALTER TABLE ONLY public.app_features ADD CONSTRAINT app_features_pkey PRIMARY KEY (key);
ALTER TABLE ONLY public.app_features ADD CONSTRAINT app_features_updated_by_admin_id_fkey FOREIGN KEY (updated_by_admin_id) REFERENCES public.admins(id) ON DELETE SET NULL;

-- Node-owned (CoachNa_api drizzle/0070_private_cancel_move.sql): one side's proposal of a new time after a
-- private session is cancelled; the other side accepts (a new one-off session on the same subscription) or declines.
CREATE TABLE public.session_replacement_requests (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    booking_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    client_id uuid NOT NULL,
    requested_by_type text NOT NULL,
    requested_by_id uuid NOT NULL,
    starts_at timestamp with time zone NOT NULL,
    ends_at timestamp with time zone NOT NULL,
    note text,
    status text DEFAULT 'pending'::text NOT NULL,
    early boolean NOT NULL,
    cancel_kind text NOT NULL,
    new_booking_id uuid,
    decided_at timestamp with time zone,
    decided_by_type text,
    decided_by_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT session_replacement_requests_requested_by_type_valid CHECK ((requested_by_type = ANY (ARRAY['client'::text, 'staff'::text]))),
    CONSTRAINT session_replacement_requests_note_length CHECK (((note IS NULL) OR (char_length(note) <= 300))),
    CONSTRAINT session_replacement_requests_status_valid CHECK ((status = ANY (ARRAY['pending'::text, 'accepted'::text, 'declined'::text, 'expired'::text, 'withdrawn'::text]))),
    CONSTRAINT session_replacement_requests_cancel_kind_valid CHECK ((cancel_kind = ANY (ARRAY['client'::text, 'staff'::text, 'move'::text])))
);

ALTER TABLE ONLY public.session_replacement_requests ADD CONSTRAINT session_replacement_requests_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.session_replacement_requests ADD CONSTRAINT session_replacement_requests_booking_id_bookings_id_fk FOREIGN KEY (booking_id) REFERENCES public.bookings(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.session_replacement_requests ADD CONSTRAINT session_replacement_requests_provider_id_providers_id_fk FOREIGN KEY (provider_id) REFERENCES public.providers(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.session_replacement_requests ADD CONSTRAINT session_replacement_requests_client_id_clients_id_fk FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
CREATE UNIQUE INDEX session_replacement_requests_one_pending ON public.session_replacement_requests USING btree (booking_id) WHERE (status = 'pending'::text);
CREATE INDEX session_replacement_requests_pending_start ON public.session_replacement_requests USING btree (starts_at) WHERE (status = 'pending'::text);
CREATE INDEX session_replacement_requests_booking_idx ON public.session_replacement_requests USING btree (booking_id);
CREATE INDEX session_replacement_requests_provider_idx ON public.session_replacement_requests USING btree (provider_id);
CREATE INDEX bookings_cancelled_slot_idx ON public.bookings USING btree (slot_id) WHERE (cancelled_by IS NOT NULL);

-- CoachNa_api drizzle/0104_missing_indexes.sql.
CREATE INDEX conversations_provider_idx ON public.conversations USING btree (provider_id) WHERE (provider_id IS NOT NULL);
CREATE INDEX session_slots_open_start_idx ON public.session_slots USING btree (starts_at) WHERE ((status)::text = 'open'::text);
CREATE INDEX session_slots_open_end_idx ON public.session_slots USING btree (ends_at) WHERE ((status)::text = 'open'::text);
CREATE INDEX outbox_messages_unprocessed_idx ON public.outbox_messages USING btree (published_at) WHERE ((published_at IS NOT NULL) AND (processed_at IS NULL) AND (failed_at IS NULL));
CREATE INDEX provider_refresh_tokens_token_idx ON public.provider_refresh_tokens USING btree (token);
CREATE INDEX client_refresh_tokens_client_idx ON public.client_refresh_tokens USING btree (client_id);
CREATE INDEX client_addresses_client_idx ON public.client_addresses USING btree (client_id);
-- CoachNa_api drizzle/0106_small_indexes.sql.
CREATE INDEX subscriptions_provider_package_idx ON public.subscriptions USING btree (provider_package_id) WHERE (provider_package_id IS NOT NULL);
CREATE INDEX payments_possible_double_idx ON public.payments USING btree (possible_double_of) WHERE (possible_double_of IS NOT NULL);
CREATE INDEX payments_refund_needed_idx ON public.payments USING btree (refund_needed_at) WHERE (refund_needed_at IS NOT NULL);
CREATE INDEX gym_users_email_lower_idx ON public.gym_users USING btree (lower((email)::text));
CREATE INDEX gym_users_blocked_phone_mark_idx ON public.gym_users USING btree (blocked_phone_mark) WHERE (blocked_phone_mark IS NOT NULL);

-- CoachNa_api seat_waits, and drizzle/0109_client_deleted.sql.
CREATE TABLE public.seat_waits (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_id uuid NOT NULL,
    child_id uuid,
    provider_id uuid NOT NULL,
    rule_id uuid NOT NULL,
    package_id uuid NOT NULL,
    notified_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);
ALTER TABLE ONLY public.seat_waits
    ADD CONSTRAINT seat_waits_pkey PRIMARY KEY (id);
CREATE INDEX seat_waits_client_idx ON public.seat_waits USING btree (client_id);
CREATE UNIQUE INDEX seat_waits_one_open ON public.seat_waits USING btree (client_id, COALESCE(child_id, '00000000-0000-0000-0000-000000000000'::uuid), rule_id) WHERE (notified_at IS NULL);
CREATE INDEX seat_waits_open_rule_idx ON public.seat_waits USING btree (rule_id) WHERE (notified_at IS NULL);
CREATE INDEX coach_reviews_client_idx ON public.coach_reviews USING btree (client_id);
CREATE INDEX client_children_parent_idx ON public.client_children USING btree (client_id);

-- CoachNa_api drizzle/0110_report_and_block.sql.
CREATE TABLE public.content_reports (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    target_type text NOT NULL,
    target_id uuid NOT NULL,
    reporter_type text NOT NULL,
    reporter_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    client_id uuid NOT NULL,
    reason text NOT NULL,
    details text,
    status text DEFAULT 'open'::text NOT NULL,
    outcome text,
    decided_by uuid,
    decided_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT content_reports_target_type_valid CHECK ((target_type = ANY (ARRAY['message'::text, 'review'::text]))),
    CONSTRAINT content_reports_reporter_type_valid CHECK ((reporter_type = ANY (ARRAY['client'::text, 'staff'::text]))),
    CONSTRAINT content_reports_reason_valid CHECK ((reason = ANY (ARRAY['rude'::text, 'sexual'::text, 'threat'::text, 'spam'::text, 'other'::text]))),
    CONSTRAINT content_reports_details_length CHECK (((details IS NULL) OR ((char_length(details) >= 1) AND (char_length(details) <= 500)))),
    CONSTRAINT content_reports_decided CHECK ((((status = 'open'::text) AND (outcome IS NULL)) OR ((status = 'closed'::text) AND (outcome = ANY (ARRAY['hidden'::text, 'fine'::text])))))
);
ALTER TABLE ONLY public.content_reports
    ADD CONSTRAINT content_reports_pkey PRIMARY KEY (id);
CREATE UNIQUE INDEX content_reports_once ON public.content_reports USING btree (reporter_type, reporter_id, target_type, target_id);
CREATE INDEX content_reports_status_idx ON public.content_reports USING btree (status, created_at);
CREATE INDEX content_reports_target_idx ON public.content_reports USING btree (target_type, target_id);

CREATE TABLE public.notification_deliveries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    outbox_id uuid NOT NULL,
    channel text NOT NULL,
    status text NOT NULL,
    reason text,
    notification_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT notification_deliveries_channel_valid CHECK ((channel = ANY (ARRAY['in_app'::text, 'push'::text, 'email'::text, 'whatsapp'::text]))),
    CONSTRAINT notification_deliveries_status_valid CHECK ((status = ANY (ARRAY['sent'::text, 'skipped'::text, 'failed'::text])))
);
ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT notification_deliveries_pkey PRIMARY KEY (id);
ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT notification_deliveries_outbox_channel_unique UNIQUE (outbox_id, channel);
CREATE UNIQUE INDEX notifications_unread_chat_idx ON public.notifications USING btree (recipient_type, recipient_id, ((data ->> 'conversationId'::text))) WHERE ((type = 'new_message'::text) AND (read_at IS NULL));

-- Foreign keys to tables defined above (kept last so a plain load works).
ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT notification_deliveries_outbox_id_fkey FOREIGN KEY (outbox_id) REFERENCES public.outbox_messages(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.content_reports
    ADD CONSTRAINT content_reports_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.content_reports
    ADD CONSTRAINT content_reports_provider_id_fkey FOREIGN KEY (provider_id) REFERENCES public.providers(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.seat_waits
    ADD CONSTRAINT seat_waits_child_id_fkey FOREIGN KEY (child_id) REFERENCES public.client_children(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.seat_waits
    ADD CONSTRAINT seat_waits_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.conversation_staff_reads
    ADD CONSTRAINT conversation_staff_reads_gym_user_id_gym_users_id_fk FOREIGN KEY (gym_user_id) REFERENCES public.gym_users(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.conversations
    ADD CONSTRAINT conversations_provider_id_providers_id_fk FOREIGN KEY (provider_id) REFERENCES public.providers(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.provider_age_rules
    ADD CONSTRAINT provider_age_rules_pkey PRIMARY KEY (id);

CREATE INDEX provider_age_rules_provider_idx ON public.provider_age_rules USING btree (provider_id);

ALTER TABLE ONLY public.provider_age_rules
    ADD CONSTRAINT provider_age_rules_provider_id_providers_id_fk FOREIGN KEY (provider_id) REFERENCES public.providers(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.provider_age_rules
    ADD CONSTRAINT provider_age_rules_sport_id_sports_id_fk FOREIGN KEY (sport_id) REFERENCES public.sports(id);

-- Node migration 0135 (coaches_api drizzle/0135_group_booking.sql): group booking with split pay.
CREATE TABLE public.group_purchases (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    buyer_client_id uuid NOT NULL,
    provider_id uuid NOT NULL,
    provider_package_id uuid,
    pay_mode text NOT NULL,
    status text NOT NULL,
    total_piastres integer NOT NULL,
    language text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT group_purchases_pay_mode_valid CHECK ((pay_mode = ANY (ARRAY['all'::text, 'split'::text]))),
    CONSTRAINT group_purchases_status_valid CHECK ((status = ANY (ARRAY['holding'::text, 'buyer_paid'::text, 'done'::text, 'released'::text]))),
    CONSTRAINT group_purchases_language_valid CHECK ((language = ANY (ARRAY['ar'::text, 'en'::text]))),
    CONSTRAINT group_purchases_total_positive CHECK ((total_piastres > 0))
);

ALTER TABLE ONLY public.group_purchases
    ADD CONSTRAINT group_purchases_pkey PRIMARY KEY (id);

CREATE INDEX group_purchases_buyer_idx ON public.group_purchases USING btree (buyer_client_id, created_at DESC);
CREATE INDEX group_purchases_created_idx ON public.group_purchases USING btree (created_at DESC);
CREATE INDEX group_purchases_provider_idx ON public.group_purchases USING btree (provider_id);
CREATE INDEX group_purchases_holding_idx ON public.group_purchases USING btree (created_at) WHERE (status = 'holding'::text);

ALTER TABLE ONLY public.group_purchases
    ADD CONSTRAINT group_purchases_buyer_client_id_fkey FOREIGN KEY (buyer_client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.group_purchases
    ADD CONSTRAINT group_purchases_provider_id_fkey FOREIGN KEY (provider_id) REFERENCES public.providers(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.group_purchases
    ADD CONSTRAINT group_purchases_provider_package_id_fkey FOREIGN KEY (provider_package_id) REFERENCES public.provider_packages(id) ON DELETE SET NULL;

CREATE TABLE public.group_purchase_people (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    group_purchase_id uuid NOT NULL,
    "position" smallint NOT NULL,
    kind text NOT NULL,
    client_id uuid NOT NULL,
    child_id uuid,
    subscription_id uuid,
    full_name text NOT NULL,
    phone text,
    email text,
    gender text,
    share_piastres integer NOT NULL,
    payer text NOT NULL,
    payment_id uuid,
    link_expires_at timestamp with time zone,
    refund_needed_at timestamp with time zone,
    refunded_at timestamp with time zone,
    refunded_piastres integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT group_purchase_people_kind_valid CHECK ((kind = ANY (ARRAY['me'::text, 'friend'::text, 'child'::text]))),
    CONSTRAINT group_purchase_people_payer_valid CHECK ((payer = ANY (ARRAY['buyer'::text, 'self'::text]))),
    CONSTRAINT group_purchase_people_gender_valid CHECK (((gender IS NULL) OR (gender = ANY (ARRAY['male'::text, 'female'::text])))),
    CONSTRAINT group_purchase_people_share_positive CHECK ((share_piastres > 0))
);

ALTER TABLE ONLY public.group_purchase_people
    ADD CONSTRAINT group_purchase_people_pkey PRIMARY KEY (id);

CREATE UNIQUE INDEX group_purchase_people_position_unique ON public.group_purchase_people USING btree (group_purchase_id, "position");
CREATE INDEX group_purchase_people_subscription_idx ON public.group_purchase_people USING btree (subscription_id);
CREATE INDEX group_purchase_people_client_idx ON public.group_purchase_people USING btree (client_id);
CREATE INDEX group_purchase_people_payment_idx ON public.group_purchase_people USING btree (payment_id);
CREATE INDEX group_purchase_people_link_expiry_idx ON public.group_purchase_people USING btree (link_expires_at) WHERE (payment_id IS NOT NULL);
CREATE INDEX group_purchase_people_refund_idx ON public.group_purchase_people USING btree (refund_needed_at DESC) WHERE (refund_needed_at IS NOT NULL);

ALTER TABLE ONLY public.group_purchase_people
    ADD CONSTRAINT group_purchase_people_group_purchase_id_fkey FOREIGN KEY (group_purchase_id) REFERENCES public.group_purchases(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.group_purchase_people
    ADD CONSTRAINT group_purchase_people_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;
ALTER TABLE ONLY public.group_purchase_people
    ADD CONSTRAINT group_purchase_people_child_id_fkey FOREIGN KEY (child_id) REFERENCES public.client_children(id) ON DELETE SET NULL;
ALTER TABLE ONLY public.group_purchase_people
    ADD CONSTRAINT group_purchase_people_subscription_id_fkey FOREIGN KEY (subscription_id) REFERENCES public.subscriptions(id) ON DELETE SET NULL;
ALTER TABLE ONLY public.group_purchase_people
    ADD CONSTRAINT group_purchase_people_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES public.payments(id) ON DELETE SET NULL;

CREATE INDEX clients_source_idx ON public.clients USING btree (source, created_at DESC) WHERE (source <> 'app'::text);
ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_invited_by_client_id_fkey FOREIGN KEY (invited_by_client_id) REFERENCES public.clients(id) ON DELETE SET NULL;
CREATE INDEX subscriptions_group_purchase_idx ON public.subscriptions USING btree (group_purchase_id) WHERE (group_purchase_id IS NOT NULL);
ALTER TABLE ONLY public.subscriptions
    ADD CONSTRAINT subscriptions_group_purchase_id_fkey FOREIGN KEY (group_purchase_id) REFERENCES public.group_purchases(id) ON DELETE SET NULL;
CREATE INDEX payments_group_purchase_idx ON public.payments USING btree (group_purchase_id) WHERE (group_purchase_id IS NOT NULL);
CREATE INDEX payments_group_failed_idx ON public.payments USING btree (created_at) WHERE ((purpose = 'group'::text) AND (status = 'failed'::text));
ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_group_purchase_id_fkey FOREIGN KEY (group_purchase_id) REFERENCES public.group_purchases(id);
-- Node migration 0141: indexes for the redesigned admin panel.
CREATE INDEX payments_paid_at_idx ON public.payments USING btree (paid_at) WHERE (paid_at IS NOT NULL);
CREATE INDEX session_slots_starts_at_idx ON public.session_slots USING btree (starts_at);
CREATE INDEX providers_pending_idx ON public.providers USING btree (COALESCE(profile_submitted_at, created_at)) WHERE ((status)::text = 'pending_review'::text);
CREATE INDEX subscriptions_training_created_idx ON public.subscriptions USING btree (created_at DESC, id DESC) WHERE ((partner_type)::text = 'training'::text);
CREATE INDEX training_reviews_created_idx ON public.training_reviews USING btree (created_at DESC, id DESC);
CREATE INDEX conversations_training_last_idx ON public.conversations USING btree (last_message_at DESC NULLS LAST, id) WHERE (kind = 'training'::text);
