# 테스트용 EKS 클러스터 — App Mesh → VPC Lattice 마이그레이션 검증
# 값은 .env 에서 주입됩니다:  bash scripts/render.sh → rendered/cluster.yaml
apiVersion: eksctl.io/v1alpha5
kind: ClusterConfig

metadata:
  name: ${CLUSTER_NAME}
  region: ${AWS_REGION}
  version: "${K8S_VERSION}"
  tags:
    Environment: ${TAG_ENVIRONMENT}
    Project: ${TAG_PROJECT}
    Purpose: appmesh-to-lattice-test

# 기존 VPC 재사용 — 프라이빗 서브넷만 등록 (Pod/노드 전부 프라이빗 배치)
vpc:
  id: ${VPC_ID}
  subnets:
    private:
      ${AZ_A}:
        id: ${SUBNET_ID_AZ_A}
      ${AZ_B}:
        id: ${SUBNET_ID_AZ_B}
  clusterEndpoints:
    publicAccess: ${CLUSTER_ENDPOINT_PUBLIC_ACCESS}
    privateAccess: ${CLUSTER_ENDPOINT_PRIVATE_ACCESS}

# Secrets 암호화 (사용하지 않으려면 이 블록 전체를 제거)
secretsEncryption:
  keyARN: ${SECRETS_KMS_KEY_ARN}

iam:
  withOIDC: true
  serviceAccounts:
    # App Mesh Controller용 IRSA
    - metadata:
        name: appmesh-controller
        namespace: appmesh-system
      attachPolicyARNs:
        - arn:aws:iam::aws:policy/AWSCloudMapFullAccess
        - arn:aws:iam::aws:policy/AWSAppMeshFullAccess

managedNodeGroups:
  - name: ${NODEGROUP_NAME}
    # App Mesh 데모/Envoy 이미지 호환성을 위해 x86 기준 (ARM 사용 시 이미지 확인 필요)
    instanceType: ${NODE_INSTANCE_TYPE}
    amiFamily: AmazonLinux2023
    minSize: ${NODE_MIN_SIZE}
    desiredCapacity: ${NODE_DESIRED_CAPACITY}
    maxSize: ${NODE_MAX_SIZE}
    privateNetworking: true          # 노드/Pod 전부 프라이빗 서브넷
    subnets:
      - ${SUBNET_ID_AZ_A}
      - ${SUBNET_ID_AZ_B}
    volumeSize: ${NODE_VOLUME_SIZE}
    labels:
      role: appmesh-test
    tags:
      Environment: ${TAG_ENVIRONMENT}
      Project: ${TAG_PROJECT}

addons:
  - name: vpc-cni
  - name: coredns
  - name: kube-proxy
  - name: eks-pod-identity-agent    # Lattice 전환 시 Pod Identity 기반 SigV4 신원에 사용
  - name: metrics-server

cloudWatch:
  clusterLogging:
    enableTypes: ["api", "audit", "authenticator", "controllerManager", "scheduler"]
