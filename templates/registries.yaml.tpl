mirrors:
  "@HARBOR_HOST@":
    endpoint:
      - "@HARBOR_SCHEME@://@HARBOR_HOST@"
  "*":
    endpoint:
      - "@HARBOR_SCHEME@://@HARBOR_HOST@"
